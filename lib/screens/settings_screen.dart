import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import '../services/assessment_store.dart';
import '../services/reminder_service.dart';
import '../services/sam_segmenter.dart';
import '../services/user_settings_service.dart';
import 'camera_setup_screen.dart';
import 'field_test_screen.dart';

/// 「我的」頁面：本機端的個人化設定（不是雲端帳號系統，
/// 這個 App 走離線優先設計，所有資料只存在裝置本機）。
class SettingsScreen extends StatefulWidget {
  final AssessmentStore store;
  final ReminderService reminders;
  final SamSegmenter sam;
  const SettingsScreen({
    super.key,
    required this.store,
    required this.reminders,
    required this.sam,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _settings = UserSettingsService();
  final _nameController = TextEditingController();
  bool _notificationsEnabled = true;
  bool _advancedCamera = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final name = await _settings.getDisplayName();
    final notif = await _settings.getNotificationsEnabled();
    final advanced = await _settings.getAdvancedCamera();
    if (!mounted) return;
    setState(() {
      _nameController.text = name;
      _notificationsEnabled = notif;
      _advancedCamera = advanced;
      _loading = false;
    });
  }

  Future<void> _openCameraSetup() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
          builder: (_) => CameraSetupScreen(store: widget.store)),
    );
    await _load();
  }

  Future<void> _calibrate() async {
    final done = await calibrateTorch(context, widget.store);
    if (done && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('補光校正完成')));
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppTheme.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('顯示名稱', style: TextStyle(fontSize: 12, color: AppTheme.inkSoft)),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _nameController,
                        decoration: InputDecoration(
                          hintText: '例如：小明（僅顯示於本機，不會上傳）',
                          filled: true,
                          fillColor: AppTheme.bg,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        onChanged: _settings.setDisplayName,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: AppTheme.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppTheme.line),
                  ),
                  child: SwitchListTile(
                    title: const Text('擦藥與就醫提醒通知'),
                    subtitle: const Text(
                      '提醒時間在首頁每個傷口的選單裡設定',
                      style: TextStyle(fontSize: 11.5, color: AppTheme.inkSoft),
                    ),
                    activeThumbColor: AppTheme.blue,
                    value: _notificationsEnabled,
                    onChanged: (value) async {
                      setState(() => _notificationsEnabled = value);
                      await _settings.setNotificationsEnabled(value);
                      widget.reminders.sync().ignore();
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    title: const Text('補光校正'),
                    subtitle: const Text('對白紙拍一次，讓顏色判讀更準。換手機要重做。'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _calibrate,
                  ),
                ),
                Card(
                  child: ListTile(
                    title: const Text('實測工具'),
                    subtitle: const Text('開發測試用：檢查面積與距離誤差、匯出數據'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => FieldTestScreen(
                            store: widget.store, sam: widget.sam),
                      ),
                    ),
                  ),
                ),
                if (defaultTargetPlatform == TargetPlatform.android)
                  Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          title: const Text('進階相機（測試中）'),
                          subtitle: const Text(
                              '顏色更準確，支援的手機會拍 RAW、固定曝光並換算實際面積。切換後請重做補光校正，下次追蹤時也會請你重拍健康皮膚。'),
                          value: _advancedCamera,
                          onChanged: (value) {
                            setState(() => _advancedCamera = value);
                            _settings.setAdvancedCamera(value);
                          },
                        ),
                        ListTile(
                          title: const Text('檢查相機支援的功能'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _openCameraSetup,
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 24),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '關於',
                    style: TextStyle(fontSize: 12, color: AppTheme.inkSoft, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppTheme.line),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('邊緣運算傷口辨識系統', style: TextStyle(fontWeight: FontWeight.w700)),
                      SizedBox(height: 6),
                      Text(
                        '這是一個概念驗證（proof of concept）應用，'
                        '判讀邏輯參考 PUSH Tool 概念自行設計，非官方醫療量表。'
                        '判讀在手機上完成，本 App 不會把照片或紀錄上傳到雲端。'
                        '只有你自己選擇分享時，資料才會離開手機。',
                        style: TextStyle(fontSize: 12, color: AppTheme.inkSoft, height: 1.6),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}