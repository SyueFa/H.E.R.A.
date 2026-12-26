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
    torch: [shot(true, 1), shot(true, 2, shifts[0])],
    ambientBefore: [shot(false, 3, shifts[1])],
    ambientAfter: [shot(false, 4, shifts[2])],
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
      torch: [paper(200, 1), paper(200, 2), paper(200, 3)],
      ambientBefore: [paper(60, 4)],
      ambientAfter: [paper(60, 5)],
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
        torch: [scene(torch: true)],
        ambientBefore: [scene(torch: false)],
        ambientAfter: [
          scene(torch: false, ambient: [0.5, 0.5, 0.5])
        ],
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
