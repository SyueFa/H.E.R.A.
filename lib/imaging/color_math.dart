import 'dart:math';
import 'dart:typed_data';

typedef Rgb = ({double r, double g, double b});
typedef Lab = ({double l, double a, double b});
typedef Hsv = ({double h, double s, double v});

double srgbToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4).toDouble();

double linearToSrgb(double c) {
  final x = c.clamp(0.0, 1.0);
  return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055;
}

/// 0～255 的 sRGB 值對應的線性值。
final Float64List srgbLut = Float64List.fromList(
  List.generate(256, (i) => srgbToLinear(i / 255)),
);

double luminance(double r, double g, double b) =>
    0.2126 * r + 0.7152 * g + 0.0722 * b;

/// 線性 sRGB → CIELAB（D65）。
Lab linearToLab(double r, double g, double b) {
  double f(double t) =>
      t > 216 / 24389 ? pow(t, 1 / 3).toDouble() : (24389 / 27 * t + 16) / 116;
  final x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047);
  final y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b);
  final z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883);
  return (l: 116 * y - 16, a: 500 * (x - y), b: 200 * (y - z));
}

/// 輸入 0～1 的 sRGB。色相以角度表示（0～360），灰色的色相定為 0。
Hsv srgbToHsv(double r, double g, double b) {
  final v = max(r, max(g, b));
  final d = v - min(r, min(g, b));
  if (d == 0) return (h: 0, s: 0, v: v);
  final double h;
  if (v == r) {
    h = 60 * (((g - b) / d) % 6);
  } else if (v == g) {
    h = 60 * ((b - r) / d + 2);
  } else {
    h = 60 * ((r - g) / d + 4);
  }
  return (h: h, s: d / v, v: v);
}

Hsv linearToHsv(double r, double g, double b) =>
    srgbToHsv(linearToSrgb(r), linearToSrgb(g), linearToSrgb(b));

/// 從 [from] 到 [to] 的最短色相差，範圍 -180～180，正值代表偏黃。
double hueDifference(double to, double from) => (to - from + 540) % 360 - 180;

/// CIEDE2000 色差（kL = kC = kH = 1）。
double deltaE2000(Lab p, Lab q) {
  const deg = pi / 180;
  final c7 = pow((_hypot(p.a, p.b) + _hypot(q.a, q.b)) / 2, 7);
  final g = 0.5 * (1 - sqrt(c7 / (c7 + 6103515625)));
  final a1 = p.a * (1 + g), a2 = q.a * (1 + g);
  final c1 = _hypot(a1, p.b), c2 = _hypot(a2, q.b);
  double hue(double a, double b) =>
      a == 0 && b == 0 ? 0 : (atan2(b, a) / deg) % 360;
  final h1 = hue(a1, p.b), h2 = hue(a2, q.b);

  final dL = q.l - p.l, dC = c2 - c1;
  var dh = 0.0;
  var hBar = h1 + h2;
  if (c1 * c2 != 0) {
    dh = h2 - h1;
    if (dh > 180) dh -= 360;
    if (dh < -180) dh += 360;
    if ((h1 - h2).abs() > 180) hBar += hBar < 360 ? 360 : -360;
    hBar /= 2;
  }
  final dH = 2 * sqrt(c1 * c2) * sin(dh / 2 * deg);

  final lBar = (p.l + q.l) / 2, cBar = (c1 + c2) / 2;
  final t = 1 -
      0.17 * cos((hBar - 30) * deg) +
      0.24 * cos(2 * hBar * deg) +
      0.32 * cos((3 * hBar + 6) * deg) -
      0.20 * cos((4 * hBar - 63) * deg);
  final l50 = pow(lBar - 50, 2);
  final sL = 1 + 0.015 * l50 / sqrt(20 + l50);
  final sC = 1 + 0.045 * cBar;
  final sH = 1 + 0.015 * cBar * t;
  final cb7 = pow(cBar, 7);
  final rT = -2 *
      sqrt(cb7 / (cb7 + 6103515625)) *
      sin(60 * exp(-pow((hBar - 275) / 25, 2)) * deg);
  final x = dL / sL, y = dC / sC, z = dH / sH;
  return sqrt(max(0, x * x + y * y + z * z + rT * y * z));
}

double _hypot(double a, double b) => sqrt(a * a + b * b);

/// 第 [q]（0～1）分位數，相鄰兩點之間線性內插。會排序 [values]。
double quantile(List<double> values, double q) {
  if (values.isEmpty) throw ArgumentError('沒有資料可以計算分位數');
  values.sort();
  final pos = (values.length - 1) * q;
  final lo = pos.floor(), hi = pos.ceil();
  return values[lo] + (values[hi] - values[lo]) * (pos - lo);
}
