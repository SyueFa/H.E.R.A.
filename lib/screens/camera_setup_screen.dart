import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import '../services/android_capture_service.dart';
import '../services/assessment_store.dart';
import '../services/depth_scanner.dart';
import '../services/user_settings_service.dart';
import '../services/wound_pipeline.dart';
import 'capture_screen.dart';

/// 對白紙拍一次，記下補光燈的亮度分布。
Future<bool> calibrateTorch(BuildContext context, AssessmentStore store) async {
  final done = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => CaptureScreen<bool>(
        title: '補光校正',
        resetColor: true,
        frameRatio: 0.95,
        hint: '在暗處對準一張空白的白紙，讓白紙填滿畫面，距離約 20 公分。',
        onCaptured: (capture, {required force}) async {
          final field = await const WoundPipeline().flatField(capture);
          await store.saveFlatField(field);
          return true;
        },
      ),
    ),
  );
  return done == true;
}

/// 每支手機做一次：檢查相機能力、決定拍攝模式、補光校正。
class CameraSetupScreen extends StatefulWidget {
  final AssessmentStore store;
  const CameraSetupScreen({super.key, required this.store});

  /// 這支手機還沒檢查過（包含換手機）才需要顯示。
  static Future<bool> isNeeded() async =>
      await UserSettingsService().getCheckedPhone() != await _phone();

  static Future<String> _phone() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return defaultTargetPlatform.name;
    }
    try {
      return (await CameraCapabilities.load()).phone;
    } catch (_) {
      return 'android';
    }
  }

  @override
  State<CameraSetupScreen> createState() => _CameraSetupScreenState();
}

class _CameraSetupScreenState extends State<CameraSetupScreen> {
  final _settings = UserSettingsService();
  CameraCapabilities? _capabilities;
  bool _canScan = false;
  bool _loading = true;
  bool _advanced = false;
  bool _calibrated = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    CameraCapabilities? found;
    final canScan = await DepthScanner.isSupported();
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        found = await CameraCapabilities.load();
      } catch (_) {}
    }
    // 第一次檢查時採用建議的模式；之後尊重使用者的選擇。
    final advanced = await CameraSetupScreen.isNeeded()
        ? found?.supportsFullMode ?? false
        : await _settings.getAdvancedCamera();
    if (!mounted) return;
    setState(() {
      _capabilities = found;
      _canScan = canScan;
      _advanced = advanced;
      _loading = false;
    });
  }

  Future<void> _save() async {
    await _settings.setAdvancedCamera(_advanced);
    await _settings.setCheckedPhone(await CameraSetupScreen._phone());
  }

  Future<void> _calibrate() async {
    await _save();
    if (!mounted) return;
    final done = await calibrateTorch(context, widget.store);
    if (done && mounted) setState(() => _calibrated = true);
  }

  Future<void> _finish() async {
    await _save();
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = _capabilities;
    return Scaffold(
      appBar: AppBar(title: const Text('這支手機的相機')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('每支手機只要做一次，換手機時再做一次。',
                    style: TextStyle(color: AppTheme.inkSoft)),
                const SizedBox(height: 16),
                if (c != null) ...[
                  const Text('支援的功能',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text(
                    [
                      for (final f in c.features.entries)
                        '${f.value ? '✅' : '❌'} ${f.key}',
                      '${_canScan ? '✅' : '❌'} AR 深度',
                      '對焦距離：${c.distance}',
                    ].join('\n'),
                    style: const TextStyle(height: 1.8),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    child: SwitchListTile(
                      title: const Text('使用進階相機'),
                      subtitle: Text(c.supportsFullMode
                          ? '建議開啟：這支手機可以拍 RAW 並固定曝光，顏色比較準確。'
                          : '這支手機缺少部分功能，建議關閉，使用一般相機。'),
                      value: _advanced,
                      onChanged: (v) => setState(() {
                        _advanced = v;
                        // 不同模式的補光分布不同，要重新校正。
                        _calibrated = false;
                      }),
                    ),
                  ),
                ],
                Card(
                  child: ListTile(
                    leading: Icon(
                      _calibrated ? Icons.check_circle : Icons.wb_incandescent,
                      color: _calibrated ? AppTheme.good : AppTheme.blue,
                    ),
                    title: Text(_calibrated ? '補光校正完成' : '補光校正（建議做）'),
                    subtitle: const Text('準備一張白紙，在暗處拍一次，畫面邊緣的顏色會更準。'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _calibrate,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _finish,
                  child: Text(_calibrated ? '完成' : '先跳過校正，繼續'),
                ),
              ],
            ),
    );
  }
}
