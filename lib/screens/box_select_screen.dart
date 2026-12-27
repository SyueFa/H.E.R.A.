import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../imaging/pixel_mask.dart';

/// 選擇傷口位置。有偵測結果就點選，也可以自己拖曳畫框。
class BoxSelectScreen extends StatefulWidget {
  final Uint8List photo;
  final int width, height;
  final List<PixelRect> detected;

  /// 重新框選時，先顯示上次選的框。
  final PixelRect? initial;

  const BoxSelectScreen({
    super.key,
    required this.photo,
    required this.width,
    required this.height,
    this.detected = const [],
    this.initial,
  });

  @override
  State<BoxSelectScreen> createState() => _BoxSelectScreenState();
}

class _BoxSelectScreenState extends State<BoxSelectScreen> {
  /// 太小的框多半是誤觸，也不夠像素分析。
  static const _minSide = 16;

  late PixelRect? _box = widget.initial ??
      (widget.detected.length == 1 ? widget.detected.single : null);
  Offset? _start;

  void _drag(Offset now, double scale) {
    final a = _start! / scale, b = now / scale;
    setState(() {
      _box = PixelRect(
        min(a.dx, b.dx).floor(),
        min(a.dy, b.dy).floor(),
        max(a.dx, b.dx).ceil(),
        max(a.dy, b.dy).ceil(),
      ).clampTo(widget.width, widget.height);
    });
  }

  void _tap(Offset at, double scale) {
    final x = at.dx ~/ scale, y = at.dy ~/ scale;
    final hit = widget.detected.where((b) => b.contains(x, y)).firstOrNull;
    if (hit != null) setState(() => _box = hit);
  }

  @override
  Widget build(BuildContext context) {
    final box = _box;
    final usable =
        box != null && box.width >= _minSide && box.height >= _minSide;
    return Scaffold(
      appBar: AppBar(title: const Text('框出傷口')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                widget.detected.length > 1
                    ? '找到多個傷口，點選要追蹤的那一個，或自己拖曳畫框。'
                    : '用手指拖曳畫框，框住整個傷口，框邊盡量貼近傷口邊緣。',
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: widget.width / widget.height,
                  child: LayoutBuilder(builder: (context, size) {
                    final scale = size.maxWidth / widget.width;
                    return GestureDetector(
                      key: const Key('box-canvas'),
                      // 用按下的位置當起點；onPanStart 要滑動一段才會觸發。
                      onPanDown: (d) => _start = d.localPosition,
                      onPanUpdate: (d) => _drag(d.localPosition, scale),
                      onTapUp: (d) => _tap(d.localPosition, scale),
                      child: CustomPaint(
                        foregroundPainter:
                            _BoxPainter(widget.detected, box, scale),
                        child: Image.memory(widget.photo, fit: BoxFit.fill),
                      ),
                    );
                  }),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton(
                onPressed: usable ? () => Navigator.pop(context, box) : null,
                child: const Text('確認'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BoxPainter extends CustomPainter {
  final List<PixelRect> detected;
  final PixelRect? selected;
  final double scale;
  _BoxPainter(this.detected, this.selected, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    void draw(PixelRect r, Color color, double width) => canvas.drawRect(
          Rect.fromLTRB(r.left * scale, r.top * scale, r.right * scale,
              r.bottom * scale),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..color = color,
        );
    for (final r in detected) {
      draw(r, Colors.white70, 2);
    }
    if (selected != null) draw(selected!, Colors.tealAccent, 3);
  }

  @override
  bool shouldRepaint(_BoxPainter old) =>
      old.selected != selected || old.scale != scale;
}
