import 'dart:math';
import 'dart:typed_data';
import 'body_location.dart';

/// 一圈橢圓截面：中心與兩個方向的半徑。
typedef _Section = (double x, double y, double z, double rx, double r2);

/// 用一圈圈橢圓截面組成的簡化人體。形狀是自行設定的，不含任何外部模型。
class BodyMesh {
  static const _segments = 28;
  static const _steps = 7;

  /// 模型高度與中心，用來縮放到畫面。
  static const height = 1.75;

  static final BodyMesh instance = BodyMesh._();

  /// 每個頂點三個數值。
  late final Float32List positions;
  late final Float32List normals;

  /// 每個四邊形四個頂點編號。
  late final Uint16List quads;
  late final List<BodyPart> quadParts;

  BodyMesh._() {
    final points = <double>[], quads = <int>[];
    final parts = <BodyPart>[];
    final centers = <double>[];
    void add(BodyPart part, List<_Section> outline, {bool alongZ = false}) {
      final sections = _smooth(outline);
      final base = points.length ~/ 3;
      for (final (x, y, z, rx, r2) in sections) {
        for (var i = 0; i < _segments; i++) {
          final a = 2 * pi * i / _segments;
          final c = rx * cos(a), s = r2 * sin(a);
          points.addAll(alongZ ? [x + c, y + s, z] : [x + c, y, z + s]);
          centers.addAll([x, y, z]);
        }
      }
      for (var row = 0; row + 1 < sections.length; row++) {
        for (var i = 0; i < _segments; i++) {
          final j = (i + 1) % _segments;
          final a = base + row * _segments, b = a + _segments;
          quads.addAll([a + i, a + j, b + j, b + i]);
          parts.add(part);
        }
      }
    }

    add(BodyPart.head, const [
      (0, 1.752, 0, .001, .001), (0, 1.749, 0, .020, .022), (0, 1.735, 0, .050, .060),
      (0, 1.690, 0, .076, .093), (0, 1.630, 0, .079, .098),
      (0, 1.570, .008, .068, .084), (0, 1.525, .018, .046, .056),
      (0, 1.510, .020, .020, .030),
    ]);
    add(BodyPart.neck, const [
      (0, 1.555, -.008, .050, .050), (0, 1.500, -.008, .050, .052),
      (0, 1.455, -.005, .068, .058),
    ]);
    add(BodyPart.chest, const [
      (0, 1.470, -.005, .060, .050), (0, 1.440, 0, .125, .078),
      (0, 1.390, 0, .168, .102), (0, 1.300, .004, .165, .118),
      (0, 1.200, .002, .148, .110),
    ]);
    add(BodyPart.abdomen, const [
      (0, 1.200, .002, .148, .110), (0, 1.110, 0, .134, .100),
      (0, 1.030, 0, .148, .104),
    ]);
    add(BodyPart.hip, const [
      (0, 1.030, 0, .148, .104), (0, .950, -.006, .168, .116),
      (0, .880, -.006, .166, .112), (0, .830, 0, .120, .085),
    ]);

    for (final s in const [1.0, -1.0]) {
      final left = s > 0;
      void limb(BodyPart l, BodyPart r, List<_Section> outline,
              {bool alongZ = false}) =>
          add(left ? l : r,
              [for (final (x, y, z, a, b) in outline) (x * s, y, z, a, b)],
              alongZ: alongZ);
      limb(BodyPart.leftShoulder, BodyPart.rightShoulder, const [
        (.140, 1.462, 0, .020, .020), (.172, 1.440, 0, .056, .056),
        (.196, 1.380, 0, .058, .060), (.206, 1.340, 0, .053, .056),
      ]);
      limb(BodyPart.leftUpperArm, BodyPart.rightUpperArm, const [
        (.206, 1.340, 0, .053, .056), (.224, 1.250, 0, .046, .050),
        (.240, 1.160, 0, .040, .043),
      ]);
      limb(BodyPart.leftElbow, BodyPart.rightElbow, const [
        (.240, 1.160, 0, .040, .043), (.248, 1.110, 0, .040, .043),
        (.255, 1.065, .003, .039, .041),
      ]);
      limb(BodyPart.leftForearm, BodyPart.rightForearm, const [
        (.255, 1.065, .003, .039, .041), (.266, .990, .006, .036, .039),
        (.280, .900, .010, .026, .030), (.285, .860, .012, .022, .028),
      ]);
      limb(BodyPart.leftHand, BodyPart.rightHand, const [
        (.285, .860, .012, .022, .028), (.290, .815, .014, .022, .042),
        (.295, .760, .016, .020, .044), (.298, .700, .018, .015, .034),
        (.300, .668, .018, .007, .014), (.300, .662, .018, .001, .001),
      ]);
      limb(BodyPart.leftThigh, BodyPart.rightThigh, const [
        (.078, .900, 0, .070, .095), (.086, .830, 0, .080, .094),
        (.094, .700, 0, .072, .080), (.100, .580, 0, .058, .062),
      ]);
      limb(BodyPart.leftKnee, BodyPart.rightKnee, const [
        (.100, .580, 0, .058, .062), (.101, .520, .004, .055, .060),
        (.102, .460, 0, .050, .053),
      ]);
      limb(BodyPart.leftShin, BodyPart.rightShin, const [
        (.102, .460, 0, .050, .053), (.104, .360, -.010, .053, .058),
        (.106, .220, -.008, .038, .041), (.106, .120, -.006, .032, .035),
        (.106, .070, -.004, .034, .038),
      ]);
      limb(BodyPart.leftFoot, BodyPart.rightFoot, const [
        (.106, .045, -.066, .001, .001), (.106, .045, -.062, .016, .024), (.106, .050, -.040, .034, .046),
        (.107, .056, .020, .038, .054), (.110, .040, .090, .045, .037),
        (.112, .028, .150, .044, .024), (.112, .022, .183, .026, .013), (.112, .020, .190, .001, .001),
      ], alongZ: true);
    }

    positions = Float32List.fromList(points);
    this.quads = Uint16List.fromList(quads);
    quadParts = parts;
    normals = _normals(positions, this.quads, centers);
  }

  /// 在截面之間補上平滑的中間截面。
  static List<_Section> _smooth(List<_Section> s) {
    List<double> values(_Section v) => [v.$1, v.$2, v.$3, v.$4, v.$5];
    final out = <_Section>[];
    for (var i = 0; i + 1 < s.length; i++) {
      final p = [
        for (final k in [i - 1, i, i + 1, i + 2])
          values(s[k.clamp(0, s.length - 1)]),
      ];
      for (var step = 0; step < _steps; step++) {
        final t = step / _steps;
        // Catmull-Rom 曲線會剛好通過每個設定的截面。
        final v = [
          for (var k = 0; k < 5; k++)
            0.5 *
                (2 * p[1][k] +
                    (p[2][k] - p[0][k]) * t +
                    (2 * p[0][k] - 5 * p[1][k] + 4 * p[2][k] - p[3][k]) *
                        t * t +
                    (3 * p[1][k] - p[0][k] - 3 * p[2][k] + p[3][k]) *
                        t * t * t),
        ];
        out.add((v[0], v[1], v[2], max(v[3], .001), max(v[4], .001)));
      }
    }
    return out..add(s.last);
  }

  static Float32List _normals(
      Float32List p, Uint16List quads, List<double> centers) {
    final n = Float32List(p.length);
    for (var q = 0; q < quads.length; q += 4) {
      final a = quads[q] * 3, b = quads[q + 1] * 3;
      final c = quads[q + 2] * 3, d = quads[q + 3] * 3;
      final ux = p[c] - p[a], uy = p[c + 1] - p[a + 1], uz = p[c + 2] - p[a + 2];
      final vx = p[d] - p[b], vy = p[d + 1] - p[b + 1], vz = p[d + 2] - p[b + 2];
      final nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
      for (final v in [a, b, c, d]) {
        n[v] += nx;
        n[v + 1] += ny;
        n[v + 2] += nz;
      }
    }
    for (var i = 0; i < n.length; i += 3) {
      final length =
          sqrt(n[i] * n[i] + n[i + 1] * n[i + 1] + n[i + 2] * n[i + 2]);
      // 一律朝外。
      final outward = n[i] * (p[i] - centers[i]) +
          n[i + 1] * (p[i + 1] - centers[i + 1]) +
          n[i + 2] * (p[i + 2] - centers[i + 2]);
      final scale = (outward < 0 ? -1 : 1) / max(length, 1e-12);
      n[i] *= scale;
      n[i + 1] *= scale;
      n[i + 2] *= scale;
    }
    return n;
  }
}

/// 目前的視角，負責模型座標與畫面座標的換算（平行投影）。
class BodyView {
  final double yaw, pitch, zoom;

  /// 平移量，以畫面高度為單位。
  final double panX, panY;

  const BodyView({
    this.yaw = 0,
    this.pitch = 0,
    this.zoom = 1,
    this.panX = 0,
    this.panY = 0,
  });

  /// 轉到目前視角。z 越大越靠近使用者。
  Vec3 rotate(double x, double y, double z) {
    final cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch);
    final x1 = x * cy + z * sy, z1 = z * cy - x * sy;
    return (x: x1, y: y * cp - z1 * sp, z: y * sp + z1 * cp);
  }

  double _scale(double height) => height * 0.92 / BodyMesh.height * zoom;

  ({double x, double y, double depth}) project(
      Vec3 p, double width, double height) {
    final r = rotate(p.x, p.y - BodyMesh.height / 2, p.z);
    final scale = _scale(height);
    return (
      x: width / 2 + panX * height + r.x * scale,
      y: height / 2 + panY * height - r.y * scale,
      depth: r.z,
    );
  }

  /// 點到的身體位置。沒點到身體時是 null。
  BodyLocation? pick(double sx, double sy, double width, double height) {
    final mesh = BodyMesh.instance;
    final p = mesh.positions, n = mesh.normals;
    final screen = projectAll(width, height);
    BodyLocation? best;
    var bestDepth = double.negativeInfinity;
    for (var q = 0; q < mesh.quads.length; q += 4) {
      for (final (i, j, k) in const [(0, 1, 2), (0, 2, 3)]) {
        final v = [mesh.quads[q + i], mesh.quads[q + j], mesh.quads[q + k]];
        double at(int corner, int axis) => screen[v[corner] * 3 + axis];
        final area = (at(1, 0) - at(0, 0)) * (at(2, 1) - at(0, 1)) -
            (at(2, 0) - at(0, 0)) * (at(1, 1) - at(0, 1));
        if (area.abs() < 1e-9) continue;
        final b = ((sx - at(0, 0)) * (at(2, 1) - at(0, 1)) -
                (at(2, 0) - at(0, 0)) * (sy - at(0, 1))) /
            area;
        final c = ((at(1, 0) - at(0, 0)) * (sy - at(0, 1)) -
                (sx - at(0, 0)) * (at(1, 1) - at(0, 1))) /
            area;
        final a = 1 - b - c;
        if (a < 0 || b < 0 || c < 0) continue;
        final depth = a * at(0, 2) + b * at(1, 2) + c * at(2, 2);
        if (depth <= bestDepth) continue;
        bestDepth = depth;
        double mix(Float32List values, int axis) =>
            a * values[v[0] * 3 + axis] +
            b * values[v[1] * 3 + axis] +
            c * values[v[2] * 3 + axis];
        best = BodyLocation(
          mesh.quadParts[q ~/ 4],
          (x: mix(p, 0), y: mix(p, 1), z: mix(p, 2)),
          mix(n, 2),
        );
      }
    }
    return best;
  }

  /// 所有頂點的畫面座標與深度，每個頂點三個數值。
  Float32List projectAll(double width, double height) {
    final p = BodyMesh.instance.positions;
    final out = Float32List(p.length);
    for (var i = 0; i < p.length; i += 3) {
      final s = project((x: p[i], y: p[i + 1], z: p[i + 2]), width, height);
      out[i] = s.x;
      out[i + 1] = s.y;
      out[i + 2] = s.depth;
    }
    return out;
  }

  /// 這個位置有沒有被身體擋住。
  bool isVisible(BodyLocation at, double width, double height) {
    final s = project(at.point, width, height);
    final hit = pick(s.x, s.y, width, height);
    if (hit == null) return true;
    return project(hit.point, width, height).depth - s.depth < 0.02;
  }
}
