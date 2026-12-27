import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/color_math.dart';
import 'package:hera/imaging/linear_image.dart';
import 'package:hera/imaging/pixel_mask.dart';
import 'package:hera/imaging/skin_reference.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/imaging/torch_capture.dart';
import 'package:hera/imaging/wound_segmentation.dart';
import 'package:hera/services/capture_service.dart';
import 'package:hera/services/wound_pipeline.dart';
import 'package:image/image.dart' as img;

const w = 240, h = 180;
const cx = 120, cy = 90, radius = 30;
const box = PixelRect(80, 50, 160, 130);
const skinColor = [0.75, 0.55, 0.45]; // sRGB
const woundColor = [0.65, 0.18, 0.16];

/// 合成場景：皮膚中央有圓形傷口，打上指定顏色的環境光與補光。
img.Image scene({
  required bool torch,
  List<double> ambient = const [0.15, 0.15, 0.15],
  double torchLevel = 0.7,
  List<double> skin = skinColor,
  List<double> wound = woundColor,
  int dx = 0,
  int dy = 0,
  bool glare = false,
  bool hasWound = true,
  int seed = 0,
}) {
  final texture = Random(7);
  final grain = List.generate(
      (w + 40) * (h + 40), (_) => 1 + (texture.nextDouble() - 0.5) * 0.10);
  final noise = Random(seed);
  final out = img.Image(width: w, height: h);
  for (final p in out) {
    final x = p.x - dx, y = p.y - dy;
    final d2 = (x - cx) * (x - cx) + (y - cy) * (y - cy);
    final color = hasWound && d2 <= radius * radius ? wound : skin;
    // 皮膚紋理以 2×2 為單位，縮放與模糊後仍可對齊。
    final t = grain[((y + 20) ~/ 2) * (w + 40) + (x + 20) ~/ 2];
    double ch(int c) {
      final light = ambient[c] + (torch ? torchLevel : 0);
      var v = srgbToLinear(color[c]) * light * t;
      if (glare && torch && (x - 120).abs() < 6 && (y - 90).abs() < 6) v = 1;
      return (linearToSrgb(v) * 255 + noise.nextDouble() * 2 - 1)
          .clamp(0, 255);
    }

    p.r = ch(0).round();
    p.g = ch(1).round();
    p.b = ch(2).round();
  }
  return out;
}

List<CaptureFrame> frames(List<img.Image> images) =>
    images.map(CaptureFrame.fromSrgb).toList();

CaptureResult capture({
  List<double> ambient = const [0.15, 0.15, 0.15],
  double torchLevel = 0.7,
  List<double> skin = skinColor,
  List<double> wound = woundColor,
  bool glare = false,
  bool hasWound = true,
  List<(int, int)> shifts = const [(0, 0), (0, 0), (0, 0)],
  Float32List? flatField,
}) {
  img.Image shot(bool torch, int seed, [(int, int) s = (0, 0)]) => scene(
      torch: torch, ambient: ambient, torchLevel: torchLevel, skin: skin,
      wound: wound, glare: glare, hasWound: hasWound, seed: seed,
      dx: s.$1, dy: s.$2);
  return processCapture(
    torch: frames([shot(true, 1), shot(true, 2, shifts[0])]),
    ambientBefore: frames([shot(false, 3, shifts[1])]),
    ambientAfter: frames([shot(false, 4, shifts[2])]),
    flatField: flatField,
  );
}

PixelMask truth() {
  final m = PixelMask(w, h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      m.set(x, y,
          (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius);
    }
  }
  return m;
}

Matcher retake(RetakeReason reason) => throwsA(
    isA<RetakeException>().having((e) => e.reason, 'reason', reason));

void main() {
  const skinFrame = PixelRect(10, 10, 60, 60);
  final baseline = measureBaselineSkin(capture(hasWound: false), skinFrame);

  test('補光差分後，膚色不受環境光顏色影響', () {
    Lab skinUnder(List<double> ambient) {
      final c = measureBaselineSkin(
          capture(hasWound: false, ambient: ambient), skinFrame);
      return linearToLab(c.r, c.g, c.b);
    }

    final warm = skinUnder([0.30, 0.18, 0.08]);
    final cool = skinUnder([0.10, 0.18, 0.30]);
    expect(deltaE2000(warm, cool), lessThan(1));
  });

  test('連拍有位移時仍能對齊', () {
    final still = capture();
    final moved = capture(shifts: [(5, -3), (-4, 6), (7, 2)]);
    var diff = 0.0;
    var n = 0;
    for (var y = 20; y < h - 20; y++) {
      for (var x = 20; x < w - 20; x++) {
        diff += (still.torchOnly.at(x, y).r - moved.torchOnly.at(x, y).r).abs();
        n++;
      }
    }
    expect(diff / n, lessThan(0.005));
  });

  test('RAW 檔案：曝光偏暗也能找到傷口，截斷的像素會排除', () async {
    final folder = await Directory.systemTemp.createTemp('hera_raw');
    addTearDown(() => folder.delete(recursive: true));
    // 模擬 Android 端的輸出：線性、只有四分之一亮度，左上角一點截斷。
    String write(String name, img.Image source, {bool clipped = false}) {
      final rgb = LinearImage.fromSrgb(source).data;
      final bytes = ByteData(12 + rgb.length * 4 + w * h);
      'HLIN'.codeUnits.asMap().forEach(bytes.setUint8);
      bytes.setInt32(4, w, Endian.little);
      bytes.setInt32(8, h, Endian.little);
      for (var i = 0; i < rgb.length; i++) {
        bytes.setFloat32(12 + i * 4, rgb[i] / 4, Endian.little);
      }
      if (clipped) bytes.setUint8(12 + rgb.length * 4 + 20 * w + 20, 1);
      final file = File('${folder.path}/$name')
        ..writeAsBytesSync(bytes.buffer.asUint8List());
      return file.path;
    }

    Future<ProcessedCapture> process({required bool hasWound}) =>
        const WoundPipeline().process(
          CaptureShots(
            torch: [
              write('t1', scene(torch: true, seed: 1, hasWound: hasWound),
                  clipped: true),
              write('t2', scene(torch: true, seed: 2, hasWound: hasWound)),
            ],
            ambientBefore: [
              write('b', scene(torch: false, seed: 3, hasWound: hasWound)),
            ],
            ambientAfter: [
              write('a', scene(torch: false, seed: 4, hasWound: hasWound)),
            ],
            raw: true,
            colorId: 'raw-1',
          ),
          null,
        );
    const pipeline = WoundPipeline();
    final skin = await pipeline.baselineSkin(await process(hasWound: false),
        force: false);
    final c = await process(hasWound: true);
    expect((c.raw, c.colorId), (true, 'raw-1'));
    expect(c.result.excluded.at(20, 20), true);
    expect(c.result.excluded.at(60, 20), false);
    final photo = img.decodeJpg(c.photo)!;
    expect((photo.width, photo.height), (w, h));
    final mask = (await pipeline.segment(c, box, skin)).mask!;
    expect(mask.iou(truth()), greaterThan(0.93));
  });

  test('損壞的 RAW 檔案不會被當成照片', () {
    for (final bytes in [
      Uint8List(5),
      Uint8List(40),
      Uint8List.fromList([...'HLIN'.codeUnits, 9, 0, 0, 0, 9, 0, 0, 0, 1]),
    ]) {
      expect(() => CaptureFrame.fromRaw(bytes), throwsFormatException);
    }
  });

  test('沒有紋理的白紙不會被誤判成手晃動', () {
    img.Image paper(int level, int seed) {
      final noise = Random(seed);
      final out = img.Image(width: w, height: h);
      for (final p in out) {
        final d = ((p.x - w / 2).abs() + (p.y - h / 2).abs()) / 8;
        p.setRgb(level - d + noise.nextInt(3), level - d + noise.nextInt(3),
            level - d + noise.nextInt(3));
      }
      return out;
    }

    final c = processCapture(
      torch: frames([paper(200, 1), paper(200, 2), paper(200, 3)]),
      ambientBefore: frames([paper(60, 4)]),
      ambientAfter: frames([paper(60, 5)]),
    );
    expect(buildFlatField(c.torchOnly), everyElement(greaterThan(0)));
  });

  test('環境太亮要求換地方', () {
    expect(() => capture(ambient: [0.8, 0.8, 0.8], torchLevel: 0.1),
        retake(RetakeReason.tooBright));
  });

  test('拍攝途中光線改變要求重拍', () {
    expect(
      () => processCapture(
        torch: frames([scene(torch: true)]),
        ambientBefore: frames([scene(torch: false)]),
        ambientAfter: frames([
          scene(torch: false, ambient: [0.5, 0.5, 0.5])
        ]),
      ),
      retake(RetakeReason.lightChanged),
    );
  });

  test('不同環境光、不同補光強度都能找到傷口邊界', () {
    for (final (ambient, torch) in [
      ([0.15, 0.15, 0.15], 0.7),
      ([0.30, 0.18, 0.08], 0.5),
      ([0.02, 0.02, 0.02], 0.9),
    ]) {
      final c = capture(ambient: ambient, torchLevel: torch);
      final n = normalizeBySkin(c, box, baseline);
      final s = segmentByDeltaE(n);
      expect(s.mask.iou(truth()), greaterThan(0.93), reason: '$ambient $torch');
      expect(n.skinChanged, false);
    }
  });

  test('深膚色也能建立基準並找到傷口', () {
    const dark = [0.40, 0.27, 0.20];
    final base =
        measureBaselineSkin(capture(hasWound: false, skin: dark), skinFrame);
    final n = normalizeBySkin(capture(skin: dark), box, base);
    expect(segmentByDeltaE(n).mask.iou(truth()), greaterThan(0.9));
  });

  test('反光會被排除，而且不影響邊界', () {
    final c = capture(glare: true);
    expect(c.excluded.at(120, 90), true);
    expect(c.excluded.at(30, 30), false);
    final s = segmentByDeltaE(normalizeBySkin(c, box, baseline));
    expect(s.mask.iou(truth()), greaterThan(0.93));
  });

  test('任何一張補光照片截斷都會排除，並依位移對回正確位置', () {
    final result = processCapture(
      torch: frames([
        scene(torch: true, seed: 1),
        scene(torch: true, seed: 2),
        scene(torch: true, seed: 3, glare: true, dx: 8, dy: -4),
      ]),
      ambientBefore: frames([scene(torch: false, seed: 4)]),
      ambientAfter: frames([scene(torch: false, seed: 5)]),
    );
    // 反光在傷口上的 115～125、85～95；沒有對齊的話會偏右 8 像素。
    for (final (x, y) in [(116, 90), (120, 90), (124, 94)]) {
      expect(result.excluded.at(x, y), true, reason: '$x, $y');
    }
    expect(result.excluded.at(131, 86), false);
  });

  /// 皮膚上畫好指定顏色後，用色差找邊界。
  PixelMask outline(List<double>? Function(int x, int y) paint) {
    final photo = scene(torch: true, hasWound: false);
    for (final p in photo) {
      final c = paint(p.x, p.y);
      if (c != null) p.setRgb(c[0] * 255, c[1] * 255, c[2] * 255);
    }
    final frame = CaptureFrame.fromSrgb(photo);
    final result = CaptureResult(
        torchOnly: frame.image, excluded: frame.saturated,
        torchRatio: 1, flatFieldApplied: false);
    final skin = measureBaselineSkin(result, skinFrame);
    return segmentByDeltaE(normalizeBySkin(result, box, skin)).mask;
  }

  bool inWound(int x, int y) =>
      (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius;

  test('陰影和框角落的衣物不會被當成傷口', () {
    final photo = scene(torch: true, hasWound: false);
    final mask = outline((x, y) {
      if (inWound(x, y)) return woundColor;
      if (x > 145 && y < 65) return [0.1, 0.2, 0.6];
      if (x >= 100) return null;
      // 左側的陰影：顏色相同，亮度變暗。
      final p = photo.getPixel(x, y);
      return [for (final v in [p.r, p.g, p.b]) v / 255 * 0.85];
    });
    expect(mask.at(155, 55), false, reason: '衣物');
    expect(mask.at(84, 125), false, reason: '陰影');
    expect(mask.iou(truth()), greaterThan(0.9));
  });

  test('深色結痂和偏黃的傷口也找得到', () {
    for (final color in [[0.22, 0.13, 0.10], [0.80, 0.68, 0.30]]) {
      final mask = outline((x, y) => inWound(x, y) ? color : null);
      expect(mask.iou(truth()), greaterThan(0.9), reason: '$color');
    }
  });

  test('相鄰的擦痕合併成一塊', () {
    final mask = outline(
        (x, y) => inWound(x, y) && x % 8 < 4 ? woundColor : null);
    // 沒有合併的話，中間有一半是空的，重疊只有 0.5 左右。
    for (var x = 100; x < 140; x++) {
      expect(mask.at(x, cy), true, reason: '$x');
    }
    expect(mask.iou(truth()), greaterThan(0.75));
  });

  test('門檻落在兩群數值之間', () {
    final t = splitThreshold([
      for (var i = 0; i < 100; i++) 2 + i % 3,
      for (var i = 0; i < 40; i++) 20 + i % 5,
    ]);
    expect(t, inInclusiveRange(4, 20));
    expect(splitThreshold([0, 0, 0]), 0);
  });

  test('框內沒有傷口時不會硬找出一塊', () {
    final n = normalizeBySkin(capture(hasWound: false), box, baseline);
    expect(() => segmentByDeltaE(n), retake(RetakeReason.noWound));
  });

  test('周圍皮膚變紅會被標示出來', () {
    final n = normalizeBySkin(
        capture(skin: [0.80, 0.40, 0.36]), box, baseline);
    expect(n.skinChanged, true);
  });

  test('基準照拍到傷口、非皮膚、太暗都會被擋下', () {
    expect(() => measureBaselineSkin(capture(), box),
        retake(RetakeReason.skinUneven));
    final blue = capture(hasWound: false, skin: [0.3, 0.4, 0.8]);
    expect(() => measureBaselineSkin(blue, skinFrame),
        retake(RetakeReason.notSkin));
    expect(measureBaselineSkin(blue, skinFrame, force: true).b, greaterThan(0));
    final dim = capture(
        hasWound: false, ambient: [0.001, 0.001, 0.001], torchLevel: 0.02);
    expect(() => measureBaselineSkin(dim, skinFrame, force: true),
        retake(RetakeReason.skinTooDark));
  });

  test('各種顏色分到對應的類別', () {
    const cases = {
      TissueClass.red: woundColor,
      TissueClass.dark: [0.22, 0.12, 0.10],
      TissueClass.yellow: [0.80, 0.70, 0.40],
      TissueClass.pale: [0.85, 0.82, 0.78],
      TissueClass.pink: [0.85, 0.55, 0.50],
    };
    cases.forEach((expected, color) {
      final n = normalizeBySkin(capture(wound: color), box, baseline);
      final result = analyzeTissue(n, truth());
      expect(result[expected], greaterThan(0.9), reason: expected.name);
      expect(result.values.reduce((a, b) => a + b), closeTo(1, 1e-9));
    });
  });

  test('補光分布校正能消除暗角', () {
    double falloff(int x, int y) =>
        1 - 0.5 * ((x - w / 2) * (x - w / 2) + (y - h / 2) * (y - h / 2)) /
            (w * w / 4 + h * h / 4);
    final paper = LinearImage(w, h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        for (var c = 0; c < 3; c++) {
          paper.data[(y * w + x) * 3 + c] = 0.6 * falloff(x, y);
        }
      }
    }
    final field = buildFlatField(paper);
    final center = 0.6 * falloff(w ~/ 2, h ~/ 2) / field[(h ~/ 2) * w + w ~/ 2];
    final side = 0.6 * falloff(20, h ~/ 2) / field[(h ~/ 2) * w + 20];
    expect(side / center, closeTo(1, 0.03));
  });

  test('面積換算', () {
    // 焦距 5 mm、感光元件長邊 6 mm、距離 20.5 cm：畫面長邊涵蓋 24 cm。
    const g = CameraGeometry(
        focalLengthMm: 5, sensorLongSideMm: 6, distanceCm: 20.5,
        distanceCalibrated: true);
    final a = estimateArea(maskPixels: 10000, imageLongSide: 2400, geometry: g);
    expect(a.cm2, closeTo(1.0, 1e-9));
    expect(a.method, AreaMethod.distance);

    final none = estimateArea(maskPixels: 10000, imageLongSide: 2400);
    expect(none.cm2, isNull);
    expect(none.method, AreaMethod.pixels);
  });
}
