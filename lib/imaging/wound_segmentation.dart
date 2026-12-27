import 'dart:math';
import 'dart:typed_data';
import 'color_math.dart';
import 'imaging_params.dart';
import 'linear_image.dart';
import 'pixel_mask.dart';
import 'skin_reference.dart';
import 'torch_capture.dart';

/// 以健康皮膚為準，消除距離與補光強弱造成的顏色差異。
class NormalizedWound {
  final LinearImage image;
  final PixelMask excluded;
  final PixelRect box;
  final PixelRect ring;
  final Rgb baselineSkin;

  /// 今日周圍皮膚與基準膚色的色差（ΔE2000，兩者亮度先拉到一致）。
  final double skinShift;

  const NormalizedWound({
    required this.image,
    required this.excluded,
    required this.box,
    required this.ring,
    required this.baselineSkin,
    required this.skinShift,
  });

  /// 周圍皮膚顏色變化太大，可能是紅腫。正規化會抵消這個變化，
  /// 所以一定要另外提醒使用者。
  bool get skinChanged => skinShift > ImagingParams.maxSkinShiftDeltaE;
}

/// [knownWound] 是已確認的傷口範圍，取周圍膚色時會避開。
/// [useBaselineColor] 為 true 時只校正亮度，不把周圍的顏色變化抵消掉。
NormalizedWound normalizeBySkin(
  CaptureResult capture,
  PixelRect box,
  Rgb baselineSkin, {
  PixelMask? knownWound,
  bool useBaselineColor = false,
}) {
  final source = capture.torchOnly;
  final w = source.width, h = source.height;
  final inner = box.clampTo(w, h);
  if (inner.isEmpty) throw ArgumentError('傷口框不在影像內');
  final ring = inner.expand(ImagingParams.ringExpandRatio, w, h);
  final today = medianColor(
    source,
    capture.excluded,
    ring,
    (x, y) => !inner.contains(x, y) && !(knownWound?.at(x, y) ?? false),
  );
  if (today == null) throw const RetakeException(RetakeReason.noSkinAround);
  final todayLum = luminance(today.r, today.g, today.b);
  if (todayLum < ImagingParams.minSkinLuminance) {
    throw const RetakeException(RetakeReason.skinTooDark);
  }

  final brightness =
      luminance(baselineSkin.r, baselineSkin.g, baselineSkin.b) / todayLum;
  final shift = deltaE2000(
    linearToLab(
        today.r * brightness, today.g * brightness, today.b * brightness),
    linearToLab(baselineSkin.r, baselineSkin.g, baselineSkin.b),
  );
  final gains = useBaselineColor
      ? [brightness, brightness, brightness]
      : [
          baselineSkin.r / max(today.r, 1e-4),
          baselineSkin.g / max(today.g, 1e-4),
          baselineSkin.b / max(today.b, 1e-4),
        ];

  final out = LinearImage(w, h);
  final excluded = capture.excluded.copy();
  for (var p = 0; p < w * h; p++) {
    for (var c = 0; c < 3; c++) {
      final v = source.data[p * 3 + c] * gains[c];
      if (v > 1) excluded.data[p] = 1;
      out.data[p * 3 + c] = min(v, 1);
    }
  }
  return NormalizedWound(
    image: out,
    excluded: excluded,
    box: inner,
    ring: ring,
    baselineSkin: baselineSkin,
    skinShift: shift,
  );
}

/// 用跟健康皮膚的色差找出框框內的傷口。
///
/// 框框裡有皮膚也有傷口，門檻取兩者色差的分界，每張照片不同。
({PixelMask mask, double threshold}) segmentByDeltaE(NormalizedWound wound) {
  final skin = wound.baselineSkin;
  final skinLab = linearToLab(skin.r, skin.g, skin.b);
  final box = wound.box;
  final deltas = Float32List(box.width * box.height);
  final usable = <double>[];
  var i = 0;
  for (var y = box.top; y < box.bottom; y++) {
    for (var x = box.left; x < box.right; x++, i++) {
      if (wound.excluded.at(x, y)) continue;
      final c = wound.image.at(x, y);
      final lab = linearToLab(c.r, c.g, c.b);
      deltas[i] = deltaE2000((
        l: skinLab.l + (lab.l - skinLab.l) * ImagingParams.lightnessWeight,
        a: lab.a,
        b: lab.b,
      ), skinLab);
      usable.add(deltas[i]);
    }
  }
  if (usable.isEmpty) throw const RetakeException(RetakeReason.woundGlare);
  final threshold = max(splitThreshold(usable), ImagingParams.deltaEMin);

  final raw = PixelMask(wound.image.width, wound.image.height);
  i = 0;
  for (var y = box.top; y < box.bottom; y++) {
    for (var x = box.left; x < box.right; x++, i++) {
      if (deltas[i] > threshold) raw.set(x, y, true);
    }
  }
  final side = min(box.width, box.height);
  final mask = raw
      .open(max(1, side ~/ 100))
      .keepCentralParts(
          box, ImagingParams.centralRatio, ImagingParams.minCentralShare)
      .close(max(1, side ~/ ImagingParams.mergeDivisor))
      .fillHoles()
      .keepLargeParts(ImagingParams.minPartRatio);
  if (mask.count == 0) throw const RetakeException(RetakeReason.noWound);
  return (mask: mask, threshold: threshold);
}

/// 把數值分成高低兩群，回傳差異最明顯的分界（Otsu 法）。
double splitThreshold(List<double> values) {
  const bins = 128;
  // 少數極端值會把刻度拉得太粗。
  final top = quantile([...values], 0.995);
  if (top <= 0) return 0;
  final histogram = List.filled(bins, 0);
  for (final v in values) {
    histogram[min(bins - 1, v / top * bins).floor()]++;
  }
  var total = 0.0;
  for (var i = 0; i < bins; i++) {
    total += i * histogram[i];
  }
  var low = 0, lowSum = 0.0, best = 0.0, split = 0;
  for (var i = 0; i < bins - 1; i++) {
    low += histogram[i];
    lowSum += i * histogram[i];
    final high = values.length - low;
    if (low == 0 || high == 0) continue;
    final gap = lowSum / low - (total - lowSum) / high;
    final score = gap * gap * low * high;
    if (score > best) {
      best = score;
      split = i;
    }
  }
  return (split + 1) / bins * top;
}
