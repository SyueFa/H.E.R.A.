import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/color_math.dart';

void main() {
  test('sRGB 與線性互轉後數值不變', () {
    for (var i = 0; i < 256; i++) {
      expect(linearToSrgb(srgbToLinear(i / 255)) * 255, closeTo(i, 1e-6));
    }
  });

  test('線性轉 Lab 符合標準值', () {
    final white = linearToLab(1, 1, 1);
    expect(white.l, closeTo(100, 0.01));
    expect(white.a, closeTo(0, 0.02));
    expect(white.b, closeTo(0, 0.02));
    final red = linearToLab(1, 0, 0);
    expect(red.l, closeTo(53.24, 0.02));
    expect(red.a, closeTo(80.09, 0.05));
    expect(red.b, closeTo(67.20, 0.05));
  });

  // Sharma, Wu, Dalal (2005) 公布的 CIEDE2000 驗證資料。
  const pairs = <(List<double>, List<double>, double)>[
    ([50, 2.6772, -79.7751], [50, 0, -82.7485], 2.0425),
    ([50, 0, 0], [50, -1, 2], 2.3669),
    ([50, 2.49, -0.001], [50, -2.49, 0.0009], 7.1792),
    ([50, 2.49, -0.001], [50, -2.49, 0.0011], 7.2195),
    ([50, 2.5, 0], [73, 25, -18], 27.1492),
    ([50, 2.5, 0], [58, 24, 15], 19.4535),
    ([60.2574, -34.0099, 36.2677], [60.4626, -34.1751, 39.4387], 1.2644),
    ([22.7233, 20.0904, -46.694], [23.0331, 14.973, -42.5619], 2.0373),
    ([90.8027, -2.0831, 1.441], [91.1528, -1.6435, 0.0447], 1.4441),
    ([2.0776, 0.0795, -1.135], [0.9033, -0.0636, -0.5514], 0.9082),
  ];
  test('ΔE2000 符合公開驗證資料，而且對稱', () {
    Lab lab(List<double> v) => (l: v[0], a: v[1], b: v[2]);
    for (final (p, q, expected) in pairs) {
      expect(deltaE2000(lab(p), lab(q)), closeTo(expected, 1e-4));
      expect(deltaE2000(lab(q), lab(p)), closeTo(expected, 1e-4));
    }
  });

  test('色相差取最短方向', () {
    expect(hueDifference(10, 350), 20);
    expect(hueDifference(350, 10), -20);
    expect(srgbToHsv(1, 0, 0.1).h, closeTo(354, 0.01));
  });
}
