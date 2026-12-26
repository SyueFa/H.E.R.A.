import 'dart:math';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'color_math.dart';
import 'frame_alignment.dart';
import 'imaging_params.dart';
import 'linear_image.dart';
import 'pixel_mask.dart';

/// 需要使用者重拍的原因。
enum RetakeReason {
  moved('手晃動太大，請拿穩後再拍一次'),
  lightChanged('拍攝時周圍光線改變，請再拍一次'),
  tooBright('周圍太亮，請靠近一點或換到暗一點的地方'),
  skinTooDark('照片太暗，請靠近一點再拍一次'),
  skinGlare('反光太多，請稍微換個角度'),
  skinUneven('框內顏色不均勻，請避開傷口、毛髮、痣和邊緣'),
  notSkin('框內看起來不是皮膚，請重新對準'),
  noSkinAround('傷口周圍的皮膚太少，請拉遠一點或縮小框框'),
  woundGlare('傷口上反光太多，請稍微換個角度'),
  noWound('找不到跟周圍皮膚不同的區域，請調整框框或手動塗抹');

  final String message;
  const RetakeReason(this.message);
}

class RetakeException implements Exception {
  final RetakeReason reason;
  const RetakeException(this.reason);
  @override
  String toString() => reason.message;
}

/// 一次連拍的處理結果。
class CaptureResult {
  /// 只有補光燈照亮的線性影像，後續分析都用這張。
  final LinearImage torchOnly;

  /// 反光或截斷的像素，不能計入任何統計。
  final PixelMask excluded;

  /// 補光亮度佔全部亮度的比例。
  final double torchRatio;

  /// 是否用補光分布圖校正過光斑與暗角。
  final bool flatFieldApplied;

  const CaptureResult({
    required this.torchOnly,
    required this.excluded,
    required this.torchRatio,
    required this.flatFieldApplied,
  });
}

/// 把照片縮到分析用的尺寸。
img.Image toWorkingSize(img.Image source) {
  final upright = img.bakeOrientation(source);
  final rgb = upright.convert(format: img.Format.uint8, numChannels: 3);
  final longSide = max(rgb.width, rgb.height);
  if (longSide <= ImagingParams.workingLongSide) return rgb;
  final scale = ImagingParams.workingLongSide / longSide;
  return img.copyResize(
    rgb,
    width: (rgb.width * scale).round(),
    height: (rgb.height * scale).round(),
    interpolation: img.Interpolation.average,
  );
}

/// 對齊、平均、補光差分，並找出反光與截斷的像素。
///
/// [ambientBefore]、[ambientAfter] 是開燈前後的無補光照片，兩者亮度差太多
/// 代表拍攝途中環境光改變，差分結果不可信。
CaptureResult processCapture({
  required List<img.Image> torch,
  required List<img.Image> ambientBefore,
  required List<img.Image> ambientAfter,
  Float32List? flatField,
}) {
  if (torch.isEmpty || ambientBefore.isEmpty) {
    throw ArgumentError('至少需要一張補光與一張無補光照片');
  }
  final lit = torch.map(LinearImage.fromSrgb).toList();
  final reference = lit.first;
  final w = reference.width, h = reference.height;
  final litLevel = reference.meanLuminance;

  final litMean = _alignedMean(reference, lit, required: true);
  final before = ambientBefore.map(LinearImage.fromSrgb).toList();
  final after = ambientAfter.map(LinearImage.fromSrgb).toList();
  if (after.isNotEmpty) {
    final drift = (_mean(before) - _mean(after)).abs();
    if (drift > ImagingParams.maxAmbientDrift * litLevel) {
      throw const RetakeException(RetakeReason.lightChanged);
    }
  }
  final ambient = [...before, ...after];
  // 環境幾乎全黑時，無補光照片只有雜訊，對不齊也不影響差分。
  final ambientMean = _alignedMean(
    reference,
    ambient,
    required: _mean(ambient) > 0.05 * litLevel,
  );

  final diff = LinearImage(w, h);
  for (var i = 0; i < diff.data.length; i++) {
    diff.data[i] = max(0, litMean.data[i] - ambientMean.data[i]);
  }
  final ratio = diff.meanLuminance / max(litMean.meanLuminance, 1e-6);
  if (ratio < ImagingParams.minTorchRatio) {
    throw const RetakeException(RetakeReason.tooBright);
  }

  final excluded = _findExcluded(torch, litMean, diff);
  final canFlatten = flatField != null && flatField.length == w * h;
  if (canFlatten) {
    for (var p = 0; p < w * h; p++) {
      for (var c = p * 3; c < p * 3 + 3; c++) {
        diff.data[c] /= flatField[p];
      }
    }
  }
  return CaptureResult(
    torchOnly: diff,
    excluded: excluded,
    torchRatio: ratio,
    flatFieldApplied: canFlatten,
  );
}

/// 由白紙的純補光圖建立補光分布圖，中位數正規化為 1。
Float32List buildFlatField(LinearImage whitePaper) {
  final w = whitePaper.width, h = whitePaper.height;
  final field = boxBlur(whitePaper.toLuminance(), w, h, max(w, h) ~/ 16);
  final middle = quantile(field.toList(), 0.5);
  if (middle <= 0) throw const RetakeException(RetakeReason.skinTooDark);
  for (var i = 0; i < field.length; i++) {
    // 下限避免角落極暗處被放大成雜訊。
    field[i] = max(field[i] / middle, 0.2);
  }
  return field;
}

double _mean(List<LinearImage> images) =>
    images.fold(0.0, (s, i) => s + i.meanLuminance) / images.length;

LinearImage _alignedMean(
  LinearImage reference,
  List<LinearImage> frames, {
  required bool required,
}) {
  final sum = LinearImage(reference.width, reference.height);
  final alignable = hasTexture(reference);
  for (final frame in frames) {
    Shift shift = (dx: 0, dy: 0, score: 1);
    if (alignable && !identical(frame, reference)) {
      shift = estimateShift(reference, frame);
      if (shift.score < ImagingParams.minAlignmentScore) {
        if (required) throw const RetakeException(RetakeReason.moved);
        shift = (dx: 0, dy: 0, score: 0);
      }
    }
    accumulateShifted(sum, frame, shift);
  }
  for (var i = 0; i < sum.data.length; i++) {
    sum.data[i] /= frames.length;
  }
  return sum;
}

PixelMask _findExcluded(
  List<img.Image> torch,
  LinearImage litMean,
  LinearImage diff,
) {
  final w = litMean.width, h = litMean.height;
  final mask = PixelMask(w, h);

  final reference = torch.first;
  var i = 0;
  for (final p in reference) {
    if (max(p.r, max(p.g, p.b)) >= ImagingParams.saturatedLevel) {
      mask.data[i] = 1;
    }
    i++;
  }

  final lum = diff.toLuminance();
  final around = boxBlur(lum, w, h, max(w, h) ~/ 20);
  for (var p = 0; p < w * h; p++) {
    final c = p * 3;
    final hsv =
        linearToHsv(litMean.data[c], litMean.data[c + 1], litMean.data[c + 2]);
    if (hsv.v >= ImagingParams.glareMinValue &&
        hsv.s <= ImagingParams.glareMaxSaturation &&
        lum[p] > ImagingParams.glareLocalContrast * around[p]) {
      mask.data[p] = 1;
    }
  }
  // 反光邊緣的顏色也受影響，往外多排除一圈。
  return mask.dilate(1);
}
