import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../body/body_location.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../models/healing_status.dart';
import '../services/assessment_store.dart';
import '../services/reminder_service.dart';
import '../services/report_service.dart';
import 'body_screens.dart';
import 'care_screen.dart';
import 'follow_up_flow.dart';
import 'history_screen.dart';
import 'share_screen.dart';

/// 首頁：傷口檔案列表。
class HomeScreen extends StatefulWidget {
  final AssessmentStore store;
  final FollowUpFlow flow;
  final ReminderService reminders;

  const HomeScreen({
    super.key,
    required this.store,
    required this.flow,
    required this.reminders,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<(WoundCase, HealingStatus?)>? _cases;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = <(WoundCase, HealingStatus?)>[];
      for (final c in await widget.store.getCases()) {
        final records = await widget.store.getAssessments(c.id);
        rows.add((c, records.lastOrNull?.status));
      }
      if (mounted) {
        setState(() {
          _cases = rows;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '讀取失敗：$e');
    }
  }

  Future<void> _then(Future<void> Function() action) async {
    await action();
    await _load();
  }

  Future<void> _openCare(WoundCase c) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => CareScreen(
              wound: c, store: widget.store, reminders: widget.reminders),
        ),
      );

  void _openHistory(BuildContext context, WoundCase c) => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => HistoryScreen(wound: c, store: widget.store),
        ),
      );

  Future<void> _setLocation(WoundCase c) async {
    final at = await Navigator.push<BodyLocation>(
      context,
      MaterialPageRoute(builder: (_) => BodyPickScreen(initial: c.location)),
    );
    if (at != null) await widget.store.saveCase(c.copyWith(location: at));
  }

  Future<void> _share(WoundCase c) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    // iPad 的分享選單需要一個定位點。
    final origin = (context.findRenderObject()! as RenderBox).size;
    try {
      final records = await widget.store.getAssessments(c.id);
      if (records.isEmpty) {
        say('還沒有紀錄可以匯出');
        return;
      }
      say('正在產生報告…');
      final path = await const ReportService().create(c, records);
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(ShareParams(
        files: [XFile(path, mimeType: 'application/pdf')],
        sharePositionOrigin:
            Rect.fromCenter(center: origin.center(Offset.zero), width: 1, height: 1),
      ));
    } catch (e) {
      say('匯出失敗：$e');
    }
  }

  Future<void> _shareByCode(WoundCase c) async {
    final records = await widget.store.getAssessments(c.id);
    if (!mounted) return;
    if (records.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('還沒有紀錄可以分享')));
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
          builder: (_) => ShareScreen(wound: c, records: records)),
    );
  }

  Future<void> _delete(WoundCase c) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('刪除「${c.label}」？'),
        content: const Text('所有照片、量測與擦藥紀錄都會從手機刪除，無法復原。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(foregroundColor: AppTheme.bad),
              child: const Text('刪除')),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await widget.store.deleteCase(c.id);
      await widget.reminders.sync();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('刪除時發生問題：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cases = _cases;
    return Scaffold(
      appBar: AppBar(
        title: const Text('傷口追蹤',
            style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: '傷口位置',
            icon: const Icon(Icons.accessibility_new),
            onPressed: cases == null || cases.isEmpty
                ? null
                : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => BodyOverviewScreen(
                            cases: cases, onOpen: _openHistory),
                      ),
                    ),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : cases == null
              ? const Center(child: CircularProgressIndicator())
              : cases.isEmpty
                  ? const Center(child: Text('尚未建立傷口檔案，點右下角新增'))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          for (final (c, status) in cases) _card(c, status),
                        ],
                      ),
                    ),
      floatingActionButton: FloatingActionButton(
        tooltip: '新增傷口檔案',
        onPressed: () => _then(() => widget.flow.prepare(context)),
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _card(WoundCase c, HealingStatus? status) {
    final style = status == null ? null : StatusStyle.of(status);
    final injured = c.injuredOn;
    return Card(
      child: ListTile(
        title:
            Text(c.label, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text([
          if (c.location != null && c.location!.label != c.label)
            c.location!.label,
          if (c.type != null) c.type!.label,
          if (injured != null) '${injured.month}/${injured.day} 受傷',
          if (!c.isReady) '資料未完成',
          if (style != null) '${style.emoji} ${style.label}',
        ].join('・')),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: '查看趨勢',
              icon: const Icon(Icons.show_chart),
              onPressed: () => _openHistory(context, c),
            ),
            IconButton(
              tooltip: '拍攝新紀錄',
              icon: const Icon(Icons.camera_alt, color: AppTheme.blue),
              onPressed: () => _then(() => widget.flow.run(context, c)),
            ),
            PopupMenuButton<Future<void> Function()>(
              tooltip: '更多',
              onSelected: _then,
              itemBuilder: (_) => [
                PopupMenuItem(
                    value: () => _openCare(c), child: const Text('提醒與擦藥紀錄')),
                PopupMenuItem(
                    value: () => _setLocation(c),
                    child: Text(c.location == null ? '標記傷口位置' : '修改傷口位置')),
                PopupMenuItem(
                    value: () => _share(c), child: const Text('匯出 PDF 報告')),
                PopupMenuItem(
                    value: () => _shareByCode(c),
                    child: const Text('QR Code 分享')),
                PopupMenuItem(
                    value: () => _delete(c), child: const Text('刪除檔案')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
