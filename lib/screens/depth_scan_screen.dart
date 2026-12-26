import 'dart:async';
import 'package:flutter/material.dart';
import '../imaging/depth_area.dart';
import '../models/app_theme.dart';
import '../services/capture_service.dart';
import '../services/depth_scanner.dart';

/// 掃描傷口的深度，回傳 [DepthPhoto]。
class DepthScanScreen extends StatefulWidget {
  const DepthScanScreen({super.key});

  @override
  State<DepthScanScreen> createState() => _DepthScanScreenState();
}

class _DepthScanScreenState extends State<DepthScanScreen>
    with WidgetsBindingObserver {
  /// ARCore 在 50 公分以上最準，但太遠時傷口會太小，所以取折衷。
  static const _minCm = 30, _maxCm = 50;
  static const _minPoints = 20;

  final _scanner = DepthScanner();
  ({int textureId, double aspect})? _preview;
  String? _error, _message;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scanner.failure.addListener(_failed);
    _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanner.failure.removeListener(_failed);
    unawaited(_scanner.close());
    super.dispose();
  }

  void _failed() {
    if (mounted) setState(() => _error = _scanner.failure.value);
  }

  /// 切到其他 App 時相機會被收回，直接結束掃描。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted && _preview != null) {
      Navigator.pop(context);
    }
  }

  Future<void> _open() async {
    try {
      final preview = await _scanner.open();
      if (mounted) setState(() => _preview = preview);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _snap() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final photo = await _scanner.snap();
      if (mounted) Navigator.pop(context, photo);
    } on CaptureException catch (e) {
      if (mounted) setState(() => _message = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _hint(DepthState s) {
    final cm = s.distanceCm;
    if (!s.tracking) return '慢慢左右移動手機，讓手機認識周圍環境';
    if (cm == null || s.points < _minPoints) return '還在量深度，請繼續慢慢移動';
    final distance = '約 ${cm.round()} 公分';
    if (cm < _minCm) return '$distance，請拉遠一點';
    if (cm > _maxCm) return '$distance，請靠近一點';
    return '$distance，可以拍了';
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: const Text('用 AR 量大小')),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('把傷口放在畫面正中央，距離 30～50 公分，慢慢左右移動手機。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, height: 1.5)),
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
                    : preview == null
                        ? const CircularProgressIndicator()
                        : AspectRatio(
                            aspectRatio: preview.aspect,
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Texture(textureId: preview.textureId),
                                const Icon(Icons.add,
                                    color: Colors.tealAccent, size: 48),
                              ],
                            ),
                          ),
              ),
            ),
            if (preview != null && _error == null)
              ValueListenableBuilder(
                valueListenable: _scanner.state,
                builder: (context, s, _) => Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(_message ?? _hint(s),
                          style: const TextStyle(color: Colors.white)),
                    ),
                    FilledButton.icon(
                      onPressed: s.tracking && s.points >= _minPoints && !_busy
                          ? _snap
                          : null,
                      icon: const Icon(Icons.straighten),
                      label: Text(_busy ? '處理中…' : '拍攝'),
                    ),
                  ],
                ),
              ),
            // ARCore 的使用條款要求在 App 內清楚揭露。
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                '這個功能使用 Google Play 的 AR 服務（ARCore），由 Google 提供，'
                '並受 Google 隱私權政策規範。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: AppTheme.line),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
