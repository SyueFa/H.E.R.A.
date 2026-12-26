import 'dart:math';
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
({PixelMask mask, double threshold}) segmentByDeltaE(
  NormalizedWound wound, {
  PixelMask? knownWound,
}) {
  final skin = wound.baselineSkin;
  final skinLab = linearToLab(skin.r, skin.g, skin.b);
  double deltaAt(int x, int y) {
    final c = wound.image.at(x, y);
    return deltaE2000(linearToLab(c.r, c.g, c.b), skinLab);
  }

  final ring = <double>[];
  for (var y = wound.ring.top; y < wound.ring.bottom; y++) {
    for (var x = wound.ring.left; x < wound.ring.right; x++) {
      if (wound.box.contains(x, y) || wound.excluded.at(x, y)) continue;
      if (knownWound?.at(x, y) ?? false) continue;
      ring.add(deltaAt(x, y));
    }
  }
  if (ring.length < ImagingParams.minRingPixels) {
    throw const RetakeException(RetakeReason.noSkinAround);
  }
  final threshold = quantile(ring, ImagingParams.deltaEPercentile)
      .clamp(ImagingParams.deltaEMin, ImagingParams.deltaEMax);

  final raw = PixelMask(wound.image.width, wound.image.height);
  for (var y = wound.box.top; y < wound.box.bottom; y++) {
    for (var x = wound.box.left; x < wound.box.right; x++) {
      if (!wound.excluded.at(x, y) && deltaAt(x, y) > threshold) {
        raw.set(x, y, true);
      }
    }
  }
  final r = max(1, min(wound.box.width, wound.box.height) ~/ 100);
  final mask = raw.open(r).close(r * 2).fillHoles().keepLargeParts(ImagingParams.minPartRatio);
  if (mask.count == 0) throw const RetakeException(RetakeReason.noWound);
  return (mask: mask, threshold: threshold);
}
