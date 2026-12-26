import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../imaging/pixel_mask.dart';

enum _Tool { add, erase, move }

/// 確認並修正傷口範圍。回傳修正後的遮罩。
class MaskEditScreen extends StatefulWidget {
  final Uint8List photo;
  final PixelMask automatic;

  /// 上一次的範圍，只當參考。兩次拍攝位置不同，不會完全重疊。
  final PixelMask? previous;

  /// 自動找不到邊界時顯示的提醒。
  final String? notice;

  const MaskEditScreen({
    super.key,
    required this.photo,
    required this.automatic,
    this.previous,
    this.notice,
  });

  @override
  State<MaskEditScreen> createState() => _MaskEditScreenState();
}

class _MaskEditScreenState extends State<MaskEditScreen> {
  static const _maxUndo = 20;

  late PixelMask _mask = widget.automatic.copy();
  final List<PixelMask> _undo = [];
  ui.Image? _overlay;
  ui.Image? _previousOverlay;
  bool _showPrevious = false;
  _Tool _tool = _Tool.add;
  double _brush = 12;
  Offset? _last;
  bool _rendering = false, _dirty = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    final previous = widget.previous;
    if (previous != null) {
      _render(previous.dilate(2), 0x66FFC400, exclude: previous).then((image) {
        if (mounted) setState(() => _previousOverlay = image);
      });
    }
  }

  @override
  void dispose() {
    _overlay?.dispose();
    _previousOverlay?.dispose();
    super.dispose();
  }

  /// 同時間只轉一張圖，塗抹很快時略過中間的狀態。
  Future<void> _refresh() async {
    _dirty = true;
    if (_rendering) return;
    _rendering = true;
    while (_dirty && mounted) {
      _dirty = false;
      final image = await _render(_mask, 0x8000E5FF);
      if (!mounted) {
        image.dispose();
        break;
      }
      final old = _overlay;
      setState(() => _overlay = image);
      old?.dispose();
    }
    _rendering = false;
  }

  /// [argb] 的顏色會先乘上透明度，因為 rgba8888 要求預乘。
  Future<ui.Image> _render(PixelMask mask, int argb, {PixelMask? exclude}) async {
    final a = argb >>> 24;
    int ch(int shift) => ((argb >> shift) & 0xFF) * a ~/ 255;
    final rgba = Uint8List(mask.data.length * 4);
    for (var i = 0; i < mask.data.length; i++) {
      if (mask.data[i] == 0 || (exclude != null && exclude.data[i] != 0)) {
        continue;
      }
      rgba[i * 4] = ch(16);
      rgba[i * 4 + 1] = ch(8);
      rgba[i * 4 + 2] = ch(0);
      rgba[i * 4 + 3] = a;
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: mask.width,
      height: mask.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
    return image;
  }

  void _begin(Offset at) {
    _undo.add(_mask.copy());
    if (_undo.length > _maxUndo) _undo.removeAt(0);
    _last = at;
    _stroke(at);
  }

  void _stroke(Offset to) {
    final from = _last ?? to;
    final steps = max(1, ((to - from).distance / max(1, _brush / 3)).ceil());
    for (var i = 0; i <= steps; i++) {
      _stamp(Offset.lerp(from, to, i / steps)!);
    }
    _last = to;
    _refresh();
  }

  void _stamp(Offset c) {
    final r = _brush / 2;
    for (var y = max(0, (c.dy - r).floor());
        y <= min(_mask.height - 1, (c.dy + r).ceil());
        y++) {
      for (var x = max(0, (c.dx - r).floor());
          x <= min(_mask.width - 1, (c.dx + r).ceil());
          x++) {
        final dx = x - c.dx, dy = y - c.dy;
        if (dx * dx + dy * dy <= r * r) _mask.set(x, y, _tool == _Tool.add);
      }
    }
  }

  void _restore(PixelMask mask) {
    _mask = mask;
    setState(() {});
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.automatic.width, h = widget.automatic.height;
    final moving = _tool == _Tool.move;
    return Scaffold(
      appBar: AppBar(
        title: const Text('確認傷口範圍'),
        actions: [
          IconButton(
            tooltip: '復原',
            onPressed:
                _undo.isEmpty ? null : () => _restore(_undo.removeLast()),
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: '恢復自動結果',
            onPressed: () {
              _undo.add(_mask);
              _restore(widget.automatic.copy());
            },
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                widget.notice ?? '藍色是傷口範圍。有錯的話，用筆刷補上或擦掉。',
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: ClipRect(
                child: InteractiveViewer(
                  maxScale: 8,
                  panEnabled: moving,
                  scaleEnabled: moving,
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: w / h,
                      child: LayoutBuilder(builder: (context, size) {
                        final scale = size.maxWidth / w;
                        final canvas = Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.memory(widget.photo, fit: BoxFit.fill),
                            if (_showPrevious)
                              RawImage(
                                  image: _previousOverlay, fit: BoxFit.fill),
                            RawImage(image: _overlay, fit: BoxFit.fill),
                          ],
                        );
                        if (moving) return canvas;
                        return GestureDetector(
                          key: const Key('mask-canvas'),
                          onPanDown: (d) => _begin(d.localPosition / scale),
                          onPanUpdate: (d) => _stroke(d.localPosition / scale),
                          onPanEnd: (_) => setState(() => _last = null),
                          onPanCancel: () => setState(() => _last = null),
                          child: canvas,
                        );
                      }),
                    ),
                  ),
                ),
              ),
            ),
            SegmentedButton<_Tool>(
              segments: const [
                ButtonSegment(
                    value: _Tool.add,
                    icon: Icon(Icons.brush),
                    label: Text('補上')),
                ButtonSegment(
                    value: _Tool.erase,
                    icon: Icon(Icons.auto_fix_normal),
                    label: Text('擦除')),
                ButtonSegment(
                    value: _Tool.move,
                    icon: Icon(Icons.zoom_in),
                    label: Text('縮放')),
              ],
              selected: {_tool},
              onSelectionChanged: (s) => setState(() => _tool = s.single),
            ),
            Row(
              children: [
                const SizedBox(width: 16),
                const Text('筆刷'),
                Expanded(
                  child: Slider(
                    min: 4,
                    max: 60,
                    value: _brush,
                    onChanged: (v) => setState(() => _brush = v),
                  ),
                ),
                if (_previousOverlay != null)
                  FilterChip(
                    label: const Text('上次輪廓'),
                    selected: _showPrevious,
                    onSelected: (v) => setState(() => _showPrevious = v),
                  ),
                const SizedBox(width: 12),
              ],
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton(
                onPressed: _mask.count == 0
                    ? null
                    : () => Navigator.pop(context, _mask),
                child: const Text('範圍正確，下一步'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
