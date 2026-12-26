import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import '../services/assessment_store.dart';
import '../services/reminder_service.dart';
import '../services/report_service.dart';
import '../services/sam_segmenter.dart';
import '../services/wound_detector.dart';
import 'follow_up_flow.dart';
import 'home_screen.dart';
import 'settings_screen.dart';

/// App 的根層外殼：在這裡建立「只有一份」的 AssessmentStore 實例，
/// 往下傳給各個分頁共用，並提供底部導覽在「檔案」「我的」之間切換。
class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  final _store = AssessmentStore();
  final _detector = WoundDetector();
  final _sam = SamSegmenter();
  late final _flow =
      FollowUpFlow(
          store: _store, detector: _detector, sam: _sam, reminders: _reminders);
  late final _reminders = ReminderService(_store);
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    // 時區可能改變，開啟時重排一次。失敗不影響其他功能。
    _reminders.sync().ignore();
    ReportService.clear().ignore();
  }

  @override
  void dispose() {
    _detector.dispose();
    _sam.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(store: _store, flow: _flow, reminders: _reminders),
      SettingsScreen(store: _store, reminders: _reminders, sam: _sam),
    ];

    return Scaffold(
      body: IndexedStack(index: _tabIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        backgroundColor: AppTheme.card,
        indicatorColor: AppTheme.bluePale,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: '檔案'),
          NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: '我的'),
        ],
      ),
    );
  }
}
