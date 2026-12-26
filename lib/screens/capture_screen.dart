import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../imaging/torch_capture.dart';
import '../models/app_theme.dart';
import '../models/camera_settings.dart';
import '../services/capture_service.dart';
import '../services/photo_storage_service.dart';
import '../services/user_settings_service.dart';
import '../services/wound_pipeline.dart';

/// 拍攝畫面。連拍並處理完後，交給 [onCaptured] 做後續檢查：
/// 丟出 [RetakeException] 會留在這個畫面請使用者重拍，成功則回傳其結果。
class CaptureScreen<T> extends StatefulWidget {
  final String title;
  final String hint;
  final bool showCenterFrame;
  final Float32List? flatField;
  final Future<T> Function(ProcessedCapture capture, {required bool force})
      onCaptured;

  /// 需要重拍時呼叫，用來統計失敗原因。
  final void Function(RetakeReason reason)? onRetake;

  /// 補光校正時重新取得 RAW 顏色係數。
  final bool resetColor;

  /// 建檔時的曝光與白平衡，手機支援時沿用。
  final CameraSettings? settings;

  /// 使用者可以自行略過的原因，連續失敗兩次後才會出現略過按鈕。
  final Set<RetakeReason> skippable;

  const CaptureScreen({
    super.key,
    required this.title,
    required this.hint,
    required this.onCaptured,
    this.showCenterFrame = false,
    this.flatField,
    this.onRetake,
    this.resetColor = false,
    this.settings,
    this.skippable = const {},
  });

  @override
  State<CaptureScreen<T>> createState() => _CaptureScreenState<T>();
}

class _CaptureScreenState<T> extends State<CaptureScreen<T>>
    with WidgetsBindingObserver {
  CaptureService? _camera;
  final _photos = PhotoStorageService();
  static const _pipeline = WoundPipeline();

  Future<void> _cameraTask = Future.value();
  bool _ready = false;
  bool _busy = false;
  String? _error;
  String? _message;
  int _skippableFailures = 0;
  ProcessedCapture? _lastSkippable;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _queue(_closeCamera);
    super.dispose();
  }

  Future<void> _closeCamera() async => _camera?.close();

  /// 開關相機依序執行，避免切換 App 時同時開關。
  Future<void> _queue(Future<void> Function() task) =>
      _cameraTask = _cameraTask.then((_) => task()).catchError((_) {});

  void _open() => _queue(() async {
        if (!mounted) return;
        try {
          await _openCamera();
          if (mounted) {
            setState(() {
              _ready = true;
              _error = null;
            });
          }
        } on CaptureException catch (e) {
          if (mounted) {
            setState(() => _error = e.permissionDenied
                ? '需要相機權限才能拍照，請到系統設定開啟。'
                : '相機無法開啟：${e.message}');
          }
        }
      });

  Future<void> _openCamera() async {
    final settings = UserSettingsService();
    final advanced = await settings.getAdvancedCamera();
    try {
      await (_camera ??= CaptureService(advanced: advanced)).open();
    } on CaptureException catch (e) {
      if (!advanced || e.permissionDenied) rethrow;
      // 有些手機的進階相機開不起來，改用一般相機，不要讓使用者卡住。
      await _camera?.close();
      await (_camera = CaptureService(advanced: false)).open();
      await settings.setAdvancedCamera(false);
      _show('這支手機無法使用進階相機，已改用一般相機');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      if (_ready) setState(() => _ready = false);
      _queue(_closeCamera);
    } else if (state == AppLifecycleState.resumed && !_ready) {
      _open();
    }
  }

  Future<void> _shoot() async {
    setState(() {
      _busy = true;
      _message = null;
      _lastSkippable = null;
    });
    CaptureShots? shots;
    try {
      shots = await _camera!.capture(
          resetColor: widget.resetColor, settings: widget.settings);
      final capture = await _pipeline.process(shots, widget.flatField);
      await _finish(capture, force: false);
    } on RetakeException catch (e) {
      widget.onRetake?.call(e.reason);
      _show(e.reason.message);
    } catch (e) {
      _show('拍攝失敗，請再試一次（$e）');
    } finally {
      if (shots != null) unawaited(_photos.deleteTemporary(shots.all));
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finish(ProcessedCapture capture, {required bool force}) async {
    try {
      final result = await widget.onCaptured(capture, force: force);
      if (mounted) Navigator.pop(context, result);
    } on RetakeException catch (e) {
      if (!widget.skippable.contains(e.reason)) rethrow;
      _skippableFailures++;
      if (_skippableFailures >= 2) _lastSkippable = capture;
      rethrow;
    }
  }

  Future<void> _skipCheck() async {
    final capture = _lastSkippable!;
    setState(() => _busy = true);
    try {
      await _finish(capture, force: true);
    } on RetakeException catch (e) {
      _show(e.reason.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (mounted) setState(() => _message = message);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(widget.hint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, height: 1.5)),
            ),
            Expanded(
              child: Center(
                child: _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white)),
                      )
                    : !_ready
                        ? const CircularProgressIndicator()
                        : _camera!.preview(
                            overlay: widget.showCenterFrame
                                ? const _CenterFrame()
                                : null,
                          ),
              ),
            ),
            if (_ready) _DistanceHint(distanceCm: _camera!.distanceCm),
            if (_message != null)
              Container(
                width: double.infinity,
                color: AppTheme.warnBg,
                padding: const EdgeInsets.all(12),
                child: Text(_message!, textAlign: TextAlign.center),
              ),
            if (_lastSkippable != null && !_busy)
              TextButton(
                onPressed: _skipCheck,
                child: const Text('這就是我的皮膚，繼續',
                    style: TextStyle(color: Colors.white)),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: _ready && !_busy ? _shoot : null,
                icon: _busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.camera),
                label: Text(_busy ? '拍攝與處理中，請拿穩…' : '拍照'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 即時距離提示。手機沒有提供距離時不顯示。
class _DistanceHint extends StatelessWidget {
  final ValueListenable<double?> distanceCm;
  const _DistanceHint({required this.distanceCm});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: distanceCm,
        builder: (context, cm, _) {
          if (cm == null) return const SizedBox.shrink();
          final text = cm < 15
              ? '太近，請拉遠一點'
              : cm > 25
                  ? '太遠，請靠近一點'
                  : '距離剛好';
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('$text（約 ${cm.round()} 公分）',
                style: const TextStyle(color: Colors.white)),
          );
        },
      );
}

class _CenterFrame extends StatelessWidget {
  const _CenterFrame();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, size) => Center(
          child: Container(
            width: size.biggest.shortestSide * WoundPipeline.skinFrameRatio,
            height: size.biggest.shortestSide * WoundPipeline.skinFrameRatio,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.tealAccent, width: 3),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      );
}
