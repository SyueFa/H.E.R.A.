import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/depth_area.dart';
import 'package:hera/imaging/pixel_mask.dart';
import 'package:hera/imaging/torch_capture.dart';
import 'package:image/image.dart' as img;

const side = 640;
const f = 1400.0;

/// 皮膚表面：給定視線方向 (x, y, 1)，回傳深度（公釐），以及這一點是不是傷口。
typedef Surface = (double z, bool wound) Function(double x, double y);

(DepthPhoto, PixelMask) shoot(
  Surface surface, {
  double noise = 0,
  double outliers = 0,
  int step = 12,
}) {
  final random = Random(1);
  double gaussian() =>
      sqrt(-2 * log(1 - random.nextDouble())) *
      cos(2 * pi * random.nextDouble());
  final mask = PixelMask(side, side);
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      mask.set(x, y,
          surface((x + 0.5 - side / 2) / f, (y + 0.5 - side / 2) / f).$2);
    }
  }
  final points = <double>[];
  for (var y = step / 2; y < side; y += step) {
    for (var x = step / 2; x < side; x += step) {
      var z = surface((x - side / 2) / f, (y - side / 2) / f).$1;
      z *= 1 + noise * gaussian();
      if (random.nextDouble() < outliers) z *= 1.1 + random.nextDouble();
      points.addAll([x, y, z.roundToDouble()]);
    }
  }
  return (
    DepthPhoto(
      photo: Uint8List(0), width: side, height: side,
      points: Float32List.fromList(points),
      fx: f, fy: f, cx: side / 2, cy: side / 2,
    ),
    mask,
  );
}

/// 以 x 軸傾斜 [degrees] 的平面，上面有半徑 [radius] 公釐的圓形傷口。
Surface plane(double degrees, {double radius = 15, double distance = 350}) {
  final t = degrees * pi / 180;
  return (x, y) {
    final z = distance / (1 - x * tan(t));
    final along = x * z / cos(t), across = y * z;
    return (z, along * along + across * across <= radius * radius);
  };
}

/// 沿 y 軸的圓柱（手臂），傷口弧長 30 公釐、長 40 公釐。
(double, bool) arm(double x, double y) {
  const r = 40.0, center = 350.0 + r;
  final a = x * x + 1, d = center * center - a * (center * center - r * r);
  if (d < 0) return (600, false);
  final z = (center - sqrt(d)) / a;
  final angle = asin(x * z / r);
  return (z, angle.abs() * r <= 15 && (y * z).abs() <= 20);
}

void main() {
  const circle = pi * 15 * 15 / 100;

  test('正拍與傾斜 40 度量到的面積相同', () {
    for (final degrees in [0.0, 20.0, 40.0]) {
      final (photo, mask) = shoot(plane(degrees));
      final result = measureDepthArea(photo, mask);
      expect(result.cm2, closeTo(circle, circle * 0.02), reason: '$degrees 度');
      expect(result.distanceCm, closeTo(35, 0.5));
    }
  });

  test('手臂的弧度會一起修正', () {
    final (photo, mask) = shoot(arm);
    expect(measureDepthArea(photo, mask).cm2, closeTo(12, 0.4));
  });

  test('有雜訊與離群點仍然穩定', () {
    final (photo, mask) = shoot(plane(20), noise: 0.01, outliers: 0.1);
    expect(measureDepthArea(photo, mask).cm2, closeTo(circle, circle * 0.05));
  });

  test('深度太少或太亂時不給數字', () {
    final poor = throwsA(isA<RetakeException>()
        .having((e) => e.reason, 'reason', RetakeReason.depthPoor));
    final (sparse, mask) = shoot(plane(0), step: 90);
    expect(() => measureDepthArea(sparse, mask), poor);
    final (noisy, _) = shoot(plane(0), noise: 0.08);
    expect(() => measureDepthArea(noisy, mask), poor);
  });

  test('旋轉照片時深度點與鏡頭參數一起轉', () {
    final source = img.Image(width: 40, height: 20);
    img.fillRect(source,
        x1: 0, y1: 0, x2: 7, y2: 7, color: img.ColorRgb8(255, 255, 255));
    final photo = DepthPhoto(
      photo: img.encodeJpg(source), width: 40, height: 20,
      points: Float32List.fromList([4, 4, 300]),
      fx: 100, fy: 200, cx: 22, cy: 9,
    );
    for (final degrees in [90, 180, 270]) {
      final r = photo.rotated(degrees);
      final image = img.decodeJpg(r.photo)!;
      expect((image.width, image.height), (r.width, r.height));
      // 深度點原本落在白色方塊上，轉完也要在白色方塊上。
      expect(image.getPixel(r.points[0].round(), r.points[1].round()).r,
          greaterThan(200), reason: '$degrees 度');
      expect((r.points[0] - r.cx) / r.fx * (degrees == 180 ? -1 : 1),
          closeTo(switch (degrees) {
            90 => (9 - 4) / 200,
            180 => (4 - 22) / 100,
            _ => (4 - 9) / 200,
          }, 1e-6));
    }
    expect(identical(photo.rotated(0), photo), true);
  });
}
