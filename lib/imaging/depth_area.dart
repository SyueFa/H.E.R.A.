import 'dart:math';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'imaging_params.dart';
import 'pixel_mask.dart';
import 'torch_capture.dart';

/// 有深度的照片。[points] 是照片座標 x、y 與深度（公釐），三個一組。
class DepthPhoto {
  final Uint8List photo;
  final int width, height;
  final Float32List points;
  final double fx, fy, cx, cy;

  const DepthPhoto({
    required this.photo,
    required this.width,
    required this.height,
    required this.points,
    required this.fx,
    required this.fy,
    required this.cx,
    required this.cy,
  });

  /// 順時針轉 90 度，照片、深度點與鏡頭參數一起轉。
  DepthPhoto rotated(int degrees) {
    var out = this;
    for (var i = 0; i < degrees ~/ 90 % 4; i++) {
      out = out._quarterTurn();
    }
    if (identical(out, this)) return this;
    final turned = img.copyRotate(img.decodeJpg(photo)!, angle: degrees);
    return DepthPhoto(
      photo: img.encodeJpg(turned, quality: 95),
      width: out.width, height: out.height, points: out.points,
      fx: out.fx, fy: out.fy, cx: out.cx, cy: out.cy,
    );
  }

  DepthPhoto _quarterTurn() {
    final turned = Float32List(points.length);
    for (var i = 0; i < points.length; i += 3) {
      turned[i] = height - points[i + 1];
      turned[i + 1] = points[i];
      turned[i + 2] = points[i + 2];
    }
    return DepthPhoto(
      photo: photo, width: height, height: width, points: turned,
      fx: fy, fy: fx, cx: height - cy, cy: cx,
    );
  }
}

typedef DepthArea = ({
  double cm2,
  double distanceCm,

  /// 深度點跟擬合曲面的平均落差，佔距離的比例。
  double residual,
  int points,
});

/// 用傷口與周圍的深度擬合平滑曲面，再把遮罩內每個像素換算成實際面積。
///
/// 深度圖很粗，直接逐點使用雜訊太大；皮膚在這個範圍內可以視為二次曲面，
/// 所以傾斜拍攝與手臂、膝蓋的弧度都能一起修正。
DepthArea measureDepthArea(DepthPhoto photo, PixelMask mask) {
  var left = mask.width, top = mask.height, right = 0, bottom = 0;
  for (var y = 0; y < mask.height; y++) {
    for (var x = 0; x < mask.width; x++) {
      if (!mask.at(x, y)) continue;
      left = min(left, x);
      right = max(right, x + 1);
      top = min(top, y);
      bottom = max(bottom, y + 1);
    }
  }
  if (right <= left) throw const RetakeException(RetakeReason.noWound);
  final u0 = (left + right) / 2, v0 = (top + bottom) / 2;
  final size = max(right - left, bottom - top) / 2;
  final reach = size * (1 + ImagingParams.depthRingRatio) + 1;

  // 平面的 1/深度 在照片上是線性的，擬合 1/深度 比擬合深度準。
  var samples = <(double, double, double)>[
    for (var i = 0; i + 2 < photo.points.length; i += 3)
      if (photo.points[i + 2] > 0 &&
          (photo.points[i] - u0).abs() <= reach &&
          (photo.points[i + 1] - v0).abs() <= reach)
        (
          (photo.points[i] - u0) / size,
          (photo.points[i + 1] - v0) / size,
          1 / photo.points[i + 2],
        ),
  ];
  const poor = RetakeException(RetakeReason.depthPoor);
  if (samples.length < ImagingParams.minDepthPoints) throw poor;

  // 先用中位數擋掉背景，再反覆擬合並去掉離群點。
  final middle = _median([for (final s in samples) s.$3]);
  samples = [
    for (final s in samples)
      if ((s.$3 / middle - 1).abs() < 0.25) s,
  ];
  final total = samples.length;
  late List<double> k;
  var spread = 0.0;
  for (var round = 0; round < 4; round++) {
    if (samples.length < max(ImagingParams.minDepthPoints, total ~/ 2)) {
      throw poor;
    }
    k = _fit(samples, samples.length >= 40 ? 6 : 3);
    final errors = [
      for (final s in samples) (_surface(k, s.$1, s.$2) / s.$3 - 1).abs(),
    ];
    spread = _median(errors) * 1.4826;
    if (round == 3) break;
    final limit = max(3 * spread, 0.002);
    samples = [
      for (final (i, s) in samples.indexed)
        if (errors[i] <= limit) s,
    ];
  }
  final distance = 1 / _surface(k, 0, 0);
  if (spread > ImagingParams.maxDepthResidual ||
      !distance.isFinite ||
      distance <= 0) {
    throw poor;
  }

  var area = 0.0;
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      if (!mask.at(x, y)) continue;
      final u = x + 0.5, v = y + 0.5;
      final a = (u - u0) / size, b = (v - v0) / size;
      final w = _surface(k, a, b);
      if (w <= 0) throw poor;
      final z = 1 / w;
      final zu = -z * z * (k[1] + 2 * k[3] * a + k[4] * b) / size;
      final zv = -z * z * (k[2] + k[4] * a + 2 * k[5] * b) / size;
      final rx = (u - photo.cx) / photo.fx, ry = (v - photo.cy) / photo.fy;
      // 像素往右、往下一格時，皮膚上對應點的位移；外積長度就是面積。
      final ux = zu * rx + z / photo.fx, uy = zu * ry;
      final vx = zv * rx, vy = zv * ry + z / photo.fy;
      final nx = uy * zv - zu * vy;
      final ny = zu * vx - ux * zv;
      final nz = ux * vy - uy * vx;
      area += sqrt(nx * nx + ny * ny + nz * nz);
    }
  }
  return (
    cm2: area / 100,
    distanceCm: distance / 10,
    residual: spread,
    points: samples.length,
  );
}

double _surface(List<double> k, double x, double y) =>
    k[0] +
    k[1] * x +
    k[2] * y +
    k[3] * x * x +
    k[4] * x * y +
    k[5] * y * y;

/// 最小平方法。[terms] 是 3（平面）或 6（二次曲面）。
List<double> _fit(List<(double, double, double)> samples, int terms) {
  final m = List.generate(terms, (_) => List.filled(terms + 1, 0.0));
  for (final (x, y, value) in samples) {
    final basis = [1.0, x, y, x * x, x * y, y * y];
    for (var i = 0; i < terms; i++) {
      for (var j = 0; j < terms; j++) {
        m[i][j] += basis[i] * basis[j];
      }
      m[i][terms] += basis[i] * value;
    }
  }
  for (var i = 0; i < terms; i++) {
    var pivot = i;
    for (var r = i + 1; r < terms; r++) {
      if (m[r][i].abs() > m[pivot][i].abs()) pivot = r;
    }
    final swap = m[i];
    m[i] = m[pivot];
    m[pivot] = swap;
    // 點都擠在一條線上，決定不了曲面。
    if (m[i][i].abs() < 1e-9) {
      throw const RetakeException(RetakeReason.depthPoor);
    }
    for (var r = 0; r < terms; r++) {
      if (r == i) continue;
      final f = m[r][i] / m[i][i];
      for (var c = i; c <= terms; c++) {
        m[r][c] -= f * m[i][c];
      }
    }
  }
  return [
    for (var i = 0; i < 6; i++) i < terms ? m[i][terms] / m[i][i] : 0.0,
  ];
}

double _median(List<double> values) =>
    (values..sort())[values.length ~/ 2];
