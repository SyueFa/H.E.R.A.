import 'color_math.dart';
import 'imaging_params.dart';
import 'linear_image.dart';
import 'pixel_mask.dart';
import 'torch_capture.dart';

/// 收集 [select] 選到且沒有被排除的像素，R、G、B 各取中位數。
Rgb? medianColor(
  LinearImage image,
  PixelMask excluded,
  PixelRect area,
  bool Function(int x, int y) select,
) {
  final r = <double>[], g = <double>[], b = <double>[];
  for (var y = area.top; y < area.bottom; y++) {
    for (var x = area.left; x < area.right; x++) {
      if (excluded.at(x, y) || !select(x, y)) continue;
      final c = image.at(x, y);
      r.add(c.r);
      g.add(c.g);
      b.add(c.b);
    }
  }
  if (r.length < ImagingParams.minRingPixels) return null;
  return (r: quantile(r, 0.5), g: quantile(g, 0.5), b: quantile(b, 0.5));
}

/// 從健康皮膚照片的對準框取得基準膚色。
///
/// 畫面不合格會丟出 [RetakeException]。[force] 為 true 時（使用者確認
/// 「這就是我的皮膚」）只略過顏色判斷，太暗或反光太多仍然不能用。
Rgb measureBaselineSkin(
  CaptureResult capture,
  PixelRect frame, {
  bool force = false,
}) {
  final area =
      frame.clampTo(capture.torchOnly.width, capture.torchOnly.height);
  if (area.isEmpty) throw ArgumentError('對準框不在影像內');

  var excluded = 0;
  for (var y = area.top; y < area.bottom; y++) {
    for (var x = area.left; x < area.right; x++) {
      if (capture.excluded.at(x, y)) excluded++;
    }
  }
  if (excluded / (area.width * area.height) >
      ImagingParams.maxExcludedRatioSkin) {
    throw const RetakeException(RetakeReason.skinGlare);
  }
  final skin =
      medianColor(capture.torchOnly, capture.excluded, area, (_, _) => true);
  if (skin == null) throw const RetakeException(RetakeReason.skinGlare);
  if (luminance(skin.r, skin.g, skin.b) < ImagingParams.minSkinLuminance) {
    throw const RetakeException(RetakeReason.skinTooDark);
  }
  if (force) return skin;

  if (!looksLikeSkin(skin)) throw const RetakeException(RetakeReason.notSkin);
  final lab = linearToLab(skin.r, skin.g, skin.b);
  final spread = <double>[];
  for (var y = area.top; y < area.bottom; y += 2) {
    for (var x = area.left; x < area.right; x += 2) {
      if (capture.excluded.at(x, y)) continue;
      final c = capture.torchOnly.at(x, y);
      spread.add(deltaE2000(linearToLab(c.r, c.g, c.b), lab));
    }
  }
  if (quantile(spread, 0.9) > ImagingParams.maxSkinDeltaESpread) {
    throw const RetakeException(RetakeReason.skinUneven);
  }
  return skin;
}

/// 只排除明顯不是皮膚的顏色（藍、綠、紫、接近灰白），不用亮度判斷，
/// 避免深膚色被擋下來。
bool looksLikeSkin(Rgb c) {
  final hsv = linearToHsv(c.r, c.g, c.b);
  return hsv.s >= 0.08 && (hsv.h <= 50 || hsv.h >= 335);
}
