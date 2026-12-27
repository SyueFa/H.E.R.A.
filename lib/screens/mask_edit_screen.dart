import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../imaging/pixel_mask.dart';
import '../services/sam_segmenter.dart';

enum _Tool {
  isWound('是傷口', Icons.add_circle_outline),
  notWound('不是', Icons.remove_circle_outline),
  add('補上', Icons.brush),
  erase('擦除', Icons.auto_fix_normal),
  move('縮放', Icons.zoom_in);

  final String label;
  final IconData icon;
  const _Tool(this.label, this.icon);

  bool get isTap => this == isWound || this == notWound;
}

/// 修正結果。提示點留著給之後調整門檻與模型用；
/// [model] 是 SAM 最近一次的輸出，回來繼續修正時要用。
typedef MaskEditResult = ({
  PixelMask mask,
  List<SamPoint> points,
  PixelMask model,
});

/// 確認並修正傷口範圍，回傳 [MaskEditResult]。
class MaskEditScreen extends StatefulWidget {
  final Uint8List photo;
  final PixelMask automatic;

  /// 回來繼續修正時，從上次的結果開始。
  final MaskEditResult? initial;

  /// 上一次的範圍，只當參考。兩次拍攝位置不同，不會完全重疊。
  final PixelMask? previous;

  /// 自動找不到邊界時顯示的提醒。
  final String? notice;

  /// SAM 只看框框的結果，讓使用者可以切換，也是點選修正的比較基準。
  final PixelMask? alternative;

  /// 依提示點重新切割。沒有 SAM 時是 null，只能用筆刷修正。
  final Future<PixelMask> Function(List<SamPoint> points)? refine;

  const MaskEditScreen({
    super.key,
    required this.photo,
    required this.automatic,
    this.initial,
    this.previous,
    this.notice,
    this.alternative,
    this.refine,
  });

  @override
  State<MaskEditScreen> createState() => _MaskEditScreenState();
}

class _MaskEditScreenState extends State<MaskEditScreen> {
  static const _maxUndo = 20;

  late PixelMask _mask = (widget.initial?.mask ?? widget.automatic).copy();
  final List<({PixelMask mask, PixelMask model, List<SamPoint> points})> _undo =
      [];

  /// SAM 最近一次的輸出，用來分辨哪些像素是這次提示才改變的。
  late PixelMask _model = widget.initial?.model ?? _firstModel;
  PixelMask get _firstModel => widget.alternative ?? widget.automatic;
  late List<SamPoint> _points = widget.initial?.points ?? const [];
  bool _refining = false;
  ui.Image? _overlay;
  ui.Image? _previousOverlay;
  bool _showPrevious = false;
  late _Tool _tool = widget.refine == null ? _Tool.add : _Tool.isWound;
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

  void _remember() {
    _undo.add((mask: _mask.copy(), model: _model, points: _points));
    if (_undo.length > _maxUndo) _undo.removeAt(0);
  }

  Future<void> _tapPoint(Offset at) async {
    if (_refining) return;
    final points = [
      ..._points,
      (x: at.dx, y: at.dy, isWound: _tool == _Tool.isWound),
    ];
    setState(() => _refining = true);
    try {
      final next = await widget.refine!(points);
      if (!mounted) return;
      _remember();
      // 只套用這次改變的部分，保留使用者先前用筆刷修過的地方。
      for (var i = 0; i < next.data.length; i++) {
        if (next.data[i] != _model.data[i]) _mask.data[i] = next.data[i];
      }
      // 自動範圍來自膚色時，SAM 可能本來就同意使用者，前後沒有差異。
      // 點到的那一塊仍要照使用者的意思改。
      _applyAt(at, next, wanted: points.last.isWound);
      _model = next;
      _points = points;
      _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('重新切割失敗，請改用筆刷修正')));
      }
    } finally {
      if (mounted) setState(() => _refining = false);
    }
  }

  void _applyAt(Offset at, PixelMask next, {required bool wanted}) {
    final x = at.dx.floor(), y = at.dy.floor();
    if (x < 0 || y < 0 || x >= _mask.width || y >= _mask.height) return;
    final value = wanted ? 1 : 0;
    final differs = PixelMask(_mask.width, _mask.height);
    for (var i = 0; i < next.data.length; i++) {
      if (next.data[i] == value && _mask.data[i] != value) differs.data[i] = 1;
    }
    final part = differs.partAt(x, y);
    for (var i = 0; i < part.data.length; i++) {
      if (part.data[i] != 0) _mask.data[i] = value;
    }
  }

  void _begin(Offset at) {
    _remember();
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

  void _undoLast() {
    final last = _undo.removeLast();
    setState(() {
      _mask = last.mask;
      _model = last.model;
      _points = last.points;
    });
    _refresh();
  }

  void _replaceWith(PixelMask mask) {
    _remember();
    setState(() {
      _mask = mask.copy();
      _model = _firstModel;
      _points = const [];
    });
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
            onPressed: _undo.isEmpty || _refining ? null : _undoLast,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: '恢復自動結果',
            onPressed:
                _refining ? null : () => _replaceWith(widget.automatic),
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
                widget.notice ??
                    (widget.refine == null
                        ? '藍色是傷口範圍。有錯的話，用筆刷補上或擦掉。'
                        : '藍色是傷口範圍。有錯的話，點一下漏掉或多出來的地方。'),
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
                          onTapUp: _tool.isTap
                              ? (d) => _tapPoint(d.localPosition / scale)
                              : null,
                          onPanDown: _tool.isTap || _refining
                              ? null
                              : (d) => _begin(d.localPosition / scale),
                          onPanUpdate: _tool.isTap || _refining
                              ? null
                              : (d) => _stroke(d.localPosition / scale),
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
            if (_refining) const LinearProgressIndicator(),
            Wrap(
              spacing: 6,
              alignment: WrapAlignment.center,
              children: [
                for (final t in _Tool.values)
                  if (!t.isTap || widget.refine != null)
                    ChoiceChip(
                      avatar: Icon(t.icon, size: 18),
                      showCheckmark: false,
                      label: Text(t.label),
                      selected: _tool == t,
                      onSelected: (_) => setState(() => _tool = t),
                    ),
                if (widget.alternative != null)
                  ActionChip(
                    label: const Text('改用 SAM 的結果'),
                    onPressed: _refining
                        ? null
                        : () => _replaceWith(widget.alternative!),
                  ),
              ],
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
                onPressed: _mask.count == 0 || _refining
                    ? null
                    : () => Navigator.pop<MaskEditResult>(
                        context,
                        (mask: _mask, points: _points, model: _model)),
                child: const Text('範圍正確，下一步'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
