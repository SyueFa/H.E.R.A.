import 'dart:math';
import 'dart:typed_data';
import 'imaging_params.dart';
import 'linear_image.dart';

typedef Shift = ({int dx, int dy, double score});

/// 估計 [moving] 相對於 [reference] 的平移。
///
/// 比對的是亮度梯度而不是亮度，補光開關造成的整體明暗差異才不會影響結果。
/// 只處理平移：連拍時間很短，旋轉與縮放可以忽略。
/// `moving(x + dx, y + dy)` 對應 `reference(x, y)`；[Shift.score] 是正規化
/// 相關係數，越接近 1 越可靠。
Shift estimateShift(LinearImage reference, LinearImage moving) {
  if (reference.width != moving.width || reference.height != moving.height) {
    throw ArgumentError('連拍影像的尺寸不同');
  }
  final levels = [
    (_gradient(reference), _gradient(moving)),
  ];
  while (max(levels.last.$1.w, levels.last.$1.h) > 128) {
    levels.add((_half(levels.last.$1), _half(levels.last.$2)));
  }

  final coarse = levels.last;
  final radius =
      max(2, (max(coarse.$1.w, coarse.$1.h) * ImagingParams.maxShiftRatio).ceil());
  var best = _search(coarse.$1, coarse.$2, 0, 0, radius);
  for (var i = levels.length - 2; i >= 0; i--) {
    best = _search(levels[i].$1, levels[i].$2, best.dx * 2, best.dy * 2, 2);
  }
  return best;
}

/// 畫面有沒有足夠的紋理可以對齊。白紙或很平滑的皮膚沒有紋理，
/// 算出來的平移只是雜訊；這種畫面稍微位移也不影響平均結果。
bool hasTexture(LinearImage image) {
  final g = _gradient(image);
  var sum = 0.0;
  for (final v in g.d) {
    sum += v;
  }
  return sum / g.d.length > ImagingParams.minTexture * image.meanLuminance;
}

/// 依平移量把 [moving] 疊加到 [sum]。超出影像的部分用最近的邊緣像素。
void accumulateShifted(LinearImage sum, LinearImage moving, Shift shift) {
  final w = sum.width, h = sum.height;
  var o = 0;
  for (var y = 0; y < h; y++) {
    final sy = (y + shift.dy).clamp(0, h - 1);
    for (var x = 0; x < w; x++) {
      final i = (sy * w + (x + shift.dx).clamp(0, w - 1)) * 3;
      sum.data[o++] += moving.data[i];
      sum.data[o++] += moving.data[i + 1];
      sum.data[o++] += moving.data[i + 2];
    }
  }
}

typedef _Plane = ({int w, int h, Float32List d});

_Plane _gradient(LinearImage image) {
  final w = image.width, h = image.height;
  // 先稍微模糊，避免雜訊主導梯度。
  final lum = boxBlur(image.toLuminance(), w, h, 2);
  final out = Float32List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final gx = lum[i + 1] - lum[i - 1], gy = lum[i + w] - lum[i - w];
      out[i] = sqrt(gx * gx + gy * gy);
    }
  }
  return (w: w, h: h, d: out);
}

_Plane _half(_Plane p) {
  final w = p.w ~/ 2, h = p.h ~/ 2;
  final out = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = 2 * y * p.w + 2 * x;
      out[y * w + x] = p.d[i] + p.d[i + 1] + p.d[i + p.w] + p.d[i + p.w + 1];
    }
  }
  return (w: w, h: h, d: out);
}

Shift _search(_Plane a, _Plane b, int cx, int cy, int radius) {
  Shift best = (dx: cx, dy: cy, score: -1);
  for (var dy = cy - radius; dy <= cy + radius; dy++) {
    for (var dx = cx - radius; dx <= cx + radius; dx++) {
      final s = _correlation(a, b, dx, dy);
      if (s > best.score) best = (dx: dx, dy: dy, score: s);
    }
  }
  return best;
}

double _correlation(_Plane a, _Plane b, int dx, int dy) {
  // 高解析度層只取樣部分像素，足夠分辨 ±2 像素的差異。
  final step = max(1, max(a.w, a.h) ~/ 200);
  var n = 0;
  var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0;
  for (var y = max(0, -dy); y < min(a.h, a.h - dy); y += step) {
    for (var x = max(0, -dx); x < min(a.w, a.w - dx); x += step) {
      final p = a.d[y * a.w + x], q = b.d[(y + dy) * a.w + x + dx];
      n++;
      sa += p;
      sb += q;
      saa += p * p;
      sbb += q * q;
      sab += p * q;
    }
  }
  if (n == 0) return -1;
  final va = saa - sa * sa / n, vb = sbb - sb * sb / n;
  if (va <= 0 || vb <= 0) return 0;
  return (sab - sa * sb / n) / sqrt(va * vb);
}
