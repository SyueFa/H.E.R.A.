import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import 'body_location.dart';
import 'body_mesh.dart';

typedef BodyMarker = ({BodyLocation location, Color color});

/// 可以旋轉、縮放與點選的人體模型。單指旋轉，雙指縮放與移動。
class BodyViewer extends StatefulWidget {
  final List<BodyMarker> markers;

  /// 點到身體時呼叫。
  final ValueChanged<BodyLocation>? onPick;

  /// 點到標記時呼叫，優先於 [onPick]。
  final ValueChanged<int>? onMarkerTap;

  const BodyViewer({
    super.key,
    this.markers = const [],
    this.onPick,
    this.onMarkerTap,
  });

  @override
  State<BodyViewer> createState() => _BodyViewerState();
}

class _BodyViewerState extends State<BodyViewer> {
  static const _markerReach = 24.0;

  BodyView _view = const BodyView();
  double _startZoom = 1;

  void _update(ScaleUpdateDetails d, Size size) => setState(() {
        final move = d.focalPointDelta;
        if (d.pointerCount < 2) {
          _view = BodyView(
            yaw: _view.yaw + move.dx * 0.01,
            pitch: (_view.pitch + move.dy * 0.008).clamp(-1.2, 1.2),
            zoom: _view.zoom, panX: _view.panX, panY: _view.panY,
          );
        } else {
          _view = BodyView(
            yaw: _view.yaw, pitch: _view.pitch,
            zoom: (_startZoom * d.scale).clamp(1.0, 5.0),
            panX: (_view.panX + move.dx / size.height).clamp(-2.0, 2.0),
            panY: (_view.panY + move.dy / size.height).clamp(-2.5, 2.5),
          );
        }
      });

  void _tap(Offset at, Size size) {
    if (widget.onMarkerTap != null) {
      var best = -1;
      var bestDistance = _markerReach;
      for (final (i, m) in widget.markers.indexed) {
        if (!_view.isVisible(m.location, size.width, size.height)) continue;
        final s = _view.project(m.location.point, size.width, size.height);
        final distance = (Offset(s.x, s.y) - at).distance;
        if (distance < bestDistance) {
          bestDistance = distance;
          best = i;
        }
      }
      if (best >= 0) return widget.onMarkerTap!(best);
    }
    final hit = _view.pick(at.dx, at.dy, size.width, size.height);
    if (hit != null) widget.onPick?.call(hit);
  }

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final size = box.biggest;
                return Semantics(
                  label: '人體模型，可以旋轉並點選部位',
                  child: GestureDetector(
                    key: const Key('body-canvas'),
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (_) => _startZoom = _view.zoom,
                    onScaleUpdate: (d) => _update(d, size),
                    onTapUp: (d) => _tap(d.localPosition, size),
                    child: ClipRect(
                      child: CustomPaint(
                        size: size,
                        painter: BodyPainter(_view, widget.markers),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, yaw) in const [
                ('正面', 0.0),
                ('左側', -1.5708),
                ('背面', 3.1416),
                ('右側', 1.5708),
              ])
                ActionChip(
                  label: Text(label),
                  onPressed: () => setState(() => _view = BodyView(yaw: yaw)),
                ),
            ],
          ),
        ],
      );
}

class BodyPainter extends CustomPainter {
  final BodyView view;
  final List<BodyMarker> markers;
  const BodyPainter(this.view, this.markers);

  @override
  void paint(Canvas canvas, Size size) {
    final mesh = BodyMesh.instance;
    final screen = view.projectAll(size.width, size.height);
    final quads = mesh.quads;

    // 由遠到近畫，近的蓋住遠的。
    final order = List.generate(quads.length ~/ 4, (i) => i);
    final depth = Float32List(order.length);
    for (final i in order) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += screen[quads[i * 4 + k] * 3 + 2];
      }
      depth[i] = sum;
    }
    order.sort((a, b) => depth[a].compareTo(depth[b]));

    final colors = Int32List(mesh.positions.length ~/ 3);
    final n = mesh.normals;
    for (var i = 0; i < colors.length; i++) {
      final r = view.rotate(n[i * 3], n[i * 3 + 1], n[i * 3 + 2]);
      // 光源在使用者的左上方。
      final light =
          (0.55 + 0.45 * (r.z * 0.8 + r.y * 0.45 - r.x * 0.3)).clamp(0.35, 1.0);
      colors[i] = Color.lerp(
              const Color(0xFF7E93A8), const Color(0xFFF1F5FA), light)!
          .toARGB32();
    }
    final positions = Float32List(colors.length * 2);
    for (var i = 0; i < colors.length; i++) {
      positions[i * 2] = screen[i * 3];
      positions[i * 2 + 1] = screen[i * 3 + 1];
    }
    final indices = Uint16List(order.length * 6);
    var out = 0;
    for (final i in order) {
      for (final k in const [0, 1, 2, 0, 2, 3]) {
        indices[out++] = quads[i * 4 + k];
      }
    }
    final vertices = ui.Vertices.raw(ui.VertexMode.triangles, positions,
        colors: colors, indices: indices);
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    vertices.dispose();

    for (final m in markers) {
      if (!view.isVisible(m.location, size.width, size.height)) continue;
      final s = view.project(m.location.point, size.width, size.height);
      final at = Offset(s.x, s.y);
      canvas.drawCircle(at, 11, Paint()..color = Colors.white);
      canvas.drawCircle(at, 8, Paint()..color = m.color);
      canvas.drawCircle(
          at,
          11,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = AppTheme.ink);
    }
  }

  @override
  bool shouldRepaint(BodyPainter old) =>
      old.view != view || old.markers != markers;
}
