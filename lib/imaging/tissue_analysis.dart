import 'color_math.dart';
import 'imaging_params.dart';
import 'pixel_mask.dart';
import 'torch_capture.dart';
import 'wound_segmentation.dart';

/// 傷口表面的顏色類別。只描述看到的顏色，不是醫療診斷。
enum TissueClass { dark, pale, yellow, red, pink }

/// 用相對於健康皮膚的明度、飽和度、色相分類，不用固定的 HSV 範圍，
/// 才不會受膚色與手機色差影響。
TissueClass classifyTissue(Hsv pixel, Hsv skin) {
  if (pixel.v < ImagingParams.darkValueRatio * skin.v) return TissueClass.dark;
  if (pixel.s < ImagingParams.paleMaxSaturation ||
      pixel.v < ImagingParams.paleMinValue) {
    return TissueClass.pale;
  }
  if (hueDifference(pixel.h, skin.h) > ImagingParams.yellowHueShift) {
    return TissueClass.yellow;
  }
  return pixel.s - skin.s > ImagingParams.redSaturationGain
      ? TissueClass.red
      : TissueClass.pink;
}

/// 各類別佔傷口的比例，合計為 1。反光太多會丟出 [RetakeException]。
Map<TissueClass, double> analyzeTissue(NormalizedWound wound, PixelMask mask) {
  // 傷口很小時內縮會把遮罩縮到不見，改用原本的遮罩。
  final inset = mask.erode(ImagingParams.maskInset);
  final area = inset.count > 0 ? inset : mask;
  final skin = linearToHsv(
      wound.baselineSkin.r, wound.baselineSkin.g, wound.baselineSkin.b);

  final counts = {for (final c in TissueClass.values) c: 0};
  var used = 0, total = 0;
  for (var y = 0; y < area.height; y++) {
    for (var x = 0; x < area.width; x++) {
      if (!area.at(x, y)) continue;
      total++;
      if (wound.excluded.at(x, y)) continue;
      used++;
      final c = wound.image.at(x, y);
      final k = classifyTissue(linearToHsv(c.r, c.g, c.b), skin);
      counts[k] = counts[k]! + 1;
    }
  }
  if (total == 0) throw const RetakeException(RetakeReason.noWound);
  if (used == 0 || 1 - used / total > ImagingParams.maxExcludedRatioWound) {
    throw const RetakeException(RetakeReason.woundGlare);
  }
  return counts.map((k, n) => MapEntry(k, n / used));
}
