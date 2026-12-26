import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import '../imaging/area_estimation.dart';
import '../imaging/depth_area.dart';
import '../imaging/torch_capture.dart';
import '../models/app_theme.dart';
import '../services/android_capture_service.dart';
import '../services/assessment_store.dart';
import '../services/dataset_export.dart';
import '../services/depth_scanner.dart';
import '../services/field_trials.dart';
import '../services/report_service.dart';
import '../services/sam_segmenter.dart';
import '../services/wound_pipeline.dart';
import 'capture_screen.dart';
import 'depth_scan_screen.dart';
import 'outline_flow.dart';

/// 給開發與測試的人用：拍已知大小的貼紙檢查誤差，並匯出數據。
class FieldTestScreen extends StatefulWidget {
  final AssessmentStore store;
  final SamSegmenter sam;
  const FieldTestScreen({super.key, required this.store, required this.sam});

  @override
  State<FieldTestScreen> createState() => _FieldTestScreenState();
}

class _FieldTestScreenState extends State<FieldTestScreen> {
  final _log = FieldTrialLog();
  final _area = TextEditingController(text: '4');
  final _distance = TextEditingController(text: '20');
  List<FieldTrial> _trials = const [];
  bool _canScan = false, _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    DepthScanner.isSupported().then((ok) {
      if (mounted) setState(() => _canScan = ok);
    });
  }

  @override
  void dispose() {
    _area.dispose();
    _distance.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final trials = await _log.load();
    if (mounted) setState(() => _trials = trials);
  }

  double? _number(TextEditingController c) {
    final value = double.tryParse(c.text.trim());
    return value != null && value > 0 && value.isFinite ? value : null;
  }

  Future<void> _run(Future<FieldTrial?> Function(double known) trial) async {
    final known = _number(_area);
    if (known == null) return _say('請先填貼紙的實際面積');
    setState(() => _busy = true);
    try {
      final result = await trial(known);
      if (result == null) return;
      await _log.add(result);
      await _load();
      final error = result.areaError;
      _say(error == null
          ? '已記錄，但這次沒有面積（${result.retakes.isEmpty ? '手機沒有提供距離' : '重拍過'}）'
          : '量到 ${result.cm2!.toStringAsFixed(2)} cm²，誤差 ${_percent(error)}');
    } on RetakeException catch (e) {
      _say(e.reason.message);
    } catch (e) {
      _say('測試失敗：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String> _phone() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return defaultTargetPlatform.name;
    }
    return (await CameraCapabilities.load()).phone;
  }

  Future<FieldTrial?> _photo(double known) async {
    final retakes = <String>[];
    final flatField = await widget.store.getFlatField();
    if (!mounted) return null;
    final capture = await Navigator.push<ProcessedCapture>(
      context,
      MaterialPageRoute(
        builder: (_) => CaptureScreen<ProcessedCapture>(
          title: '拍貼紙',
          hint: '把貼紙放在平面上，正對拍攝。用尺量好鏡頭到貼紙的距離。',
          flatField: flatField,
          onRetake: (reason) => retakes.add(reason.name),
          onCaptured: (capture, {required force}) async => capture,
        ),
      ),
    );
    if (capture == null || !mounted) return null;
    int? samMs;
    final mask = await outlineOnPhoto(
        context, widget.sam, capture.photo, capture.width, capture.height,
        onSegmented: (t) => samMs = t.inMilliseconds);
    if (mask == null) return null;
    final area = estimateArea(
      maskPixels: mask.count,
      imageLongSide: max(mask.width, mask.height),
      geometry: capture.geometry,
    );
    final record = {...capture.record}..remove('settings');
    return FieldTrial(
      at: DateTime.now(),
      method: FieldTrial.photo,
      phone: await _phone(),
      knownCm2: known,
      knownDistanceCm: _number(_distance),
      cm2: area.cm2,
      distanceCm: capture.geometry?.distanceCm,
      retakes: retakes,
      details: {
        ...record,
        'mask_pixels': mask.count,
        'sam_ms': samMs,
        'iso': capture.settings?.iso,
        'exposure_ns': capture.settings?.exposureNs,
      },
    );
  }

  Future<FieldTrial?> _ar(double known) async {
    final shot = await Navigator.push<DepthPhoto>(
        context, MaterialPageRoute(builder: (_) => const DepthScanScreen()));
    if (shot == null || !mounted) return null;
    int? samMs;
    final mask = await outlineOnPhoto(
        context, widget.sam, shot.photo, shot.width, shot.height,
        onSegmented: (t) => samMs = t.inMilliseconds);
    if (mask == null) return null;
    final area =
        await compute((a) => measureDepthArea(a.$1, a.$2), (shot, mask));
    return FieldTrial(
      at: DateTime.now(),
      method: FieldTrial.ar,
      phone: await _phone(),
      knownCm2: known,
      knownDistanceCm: _number(_distance),
      cm2: area.cm2,
      distanceCm: area.distanceCm,
      details: {
        'residual': area.residual,
        'points': area.points,
        'sam_ms': samMs,
      },
    );
  }

  Future<void> _exportCsv() async {
    final folder = await ReportService.emptyFolder();
    final file = File(p.join(folder.path, 'hera-field-test.csv'));
    // 加上 BOM，Excel 才會用 UTF-8 開啟。
    await file.writeAsString('\uFEFF${FieldTrialLog.toCsv(_trials)}');
    await _share(file.path, 'text/csv');
  }

  Future<void> _exportDataset() async {
    final agreed = await _ask(
      '匯出傷口照片？',
      '檔案包含傷口照片與你確認過的範圍，不含名稱、日期與問卷。'
          '照片仍可能認得出是誰，請先取得照片裡的人同意，並且只交給負責訓練模型的人。',
      '同意並匯出',
    );
    if (!agreed) return;
    setState(() => _busy = true);
    try {
      final result = await DatasetExport(widget.store).create();
      if (result == null) return _say('還沒有可以匯出的照片');
      await _share(result.path, 'application/zip');
    } catch (e) {
      _say('匯出失敗：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share(String path, String type) async {
    if (!mounted) return;
    // iPad 的分享選單需要一個定位點。
    final size = (context.findRenderObject()! as RenderBox).size;
    await SharePlus.instance.share(ShareParams(
      files: [XFile(path, mimeType: type)],
      sharePositionOrigin: Rect.fromCenter(
          center: size.center(Offset.zero), width: 1, height: 1),
    ));
  }

  Future<void> _clear() async {
    if (!await _ask('清除所有測試紀錄？', '清除後無法復原，需要的話請先匯出。', '清除')) return;
    await _log.clear();
    await _load();
  }

  Future<bool> _ask(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(yes)),
          ],
        ),
      ) ??
      false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  static String _percent(double v) =>
      '${v >= 0 ? '+' : ''}${(v * 100).toStringAsFixed(1)}%';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('實測工具')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('準備一張已知大小的方形貼紙（例如 2×2 公分），'
                '用尺量好距離後拍攝，每種條件至少拍 5 次。'),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: _field(_area, '貼紙面積（cm²）')),
              const SizedBox(width: 12),
              Expanded(child: _field(_distance, '實際距離（公分）')),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _run(_photo),
                icon: const Icon(Icons.camera_alt),
                label: const Text('拍照量測'),
              ),
              if (_canScan)
                FilledButton.icon(
                  onPressed: _busy ? null : () => _run(_ar),
                  icon: const Icon(Icons.straighten),
                  label: const Text('AR 量測'),
                ),
            ]),
            if (_busy) const LinearProgressIndicator(),
            for (final (method, label) in const [
              (FieldTrial.photo, '拍照量測'),
              (FieldTrial.ar, 'AR 量測'),
            ])
              _summary(label,
                  [for (final t in _trials) if (t.method == method) t]),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _trials.isEmpty || _busy ? null : _exportCsv,
              child: const Text('匯出測試數據（CSV）'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _exportDataset,
              child: const Text('匯出傷口照片與範圍（訓練用）'),
            ),
            TextButton(
              onPressed: _trials.isEmpty || _busy ? null : _clear,
              child: const Text('清除測試紀錄'),
            ),
            for (final t in _trials.reversed.take(50))
              ListTile(
                dense: true,
                title: Text(t.cm2 == null
                    ? '沒有面積'
                    : '${t.cm2!.toStringAsFixed(2)} cm²'
                        '（${_percent(t.areaError!)}）'),
                subtitle: Text([
                  t.method == FieldTrial.ar ? 'AR' : '拍照',
                  if (t.distanceCm != null)
                    '量到 ${t.distanceCm!.toStringAsFixed(1)} 公分',
                  if (t.retakes.isNotEmpty) '重拍 ${t.retakes.length} 次',
                ].join('・')),
              ),
          ],
        ),
      );

  Widget _field(TextEditingController controller, String label) => TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
            labelText: label, border: const OutlineInputBorder()),
      );

  Widget _summary(String label, List<FieldTrial> trials) {
    if (trials.isEmpty) return const SizedBox.shrink();
    final s = FieldTrialLog.summarize(trials);
    String percent(double? v) =>
        v == null ? '無資料' : '${(v * 100).toStringAsFixed(1)}%';
    return Card(
      child: ListTile(
        title: Text('$label：${s.count} 次'),
        subtitle: Text(
          '面積誤差中位數 ${percent(s.areaError)}，最大 ${percent(s.worstAreaError)}\n'
          '距離誤差中位數 ${percent(s.distanceError)}\n'
          '重拍率 ${percent(s.retakeRate)}',
          style: const TextStyle(color: AppTheme.inkSoft, height: 1.5),
        ),
      ),
    );
  }
}
