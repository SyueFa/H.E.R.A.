import 'package:flutter/material.dart';
import '../models/assessment.dart';
import '../services/assessment_store.dart';
import '../services/reminder_service.dart';
import '../services/user_settings_service.dart';
import 'visit_reminder_tile.dart';

String formatMinutes(int minutes) =>
    '${'${minutes ~/ 60}'.padLeft(2, '0')}:${'${minutes % 60}'.padLeft(2, '0')}';

/// 一個傷口的擦藥提醒時間與擦藥紀錄。
class CareScreen extends StatefulWidget {
  final WoundCase wound;
  final AssessmentStore store;
  final ReminderService reminders;
  const CareScreen({
    super.key,
    required this.wound,
    required this.store,
    required this.reminders,
  });

  @override
  State<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends State<CareScreen> {
  List<int>? _times;
  List<DateTime> _log = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final all = await widget.store.getReminders();
    final log = await widget.store.getCareLog(widget.wound.id);
    if (!mounted) return;
    setState(() {
      _times = [
        for (final r in all)
          if (r.caseId == widget.wound.id) r.minutes,
      ];
      _log = log;
    });
  }

  Future<void> _add() async {
    final time = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
      helpText: '每天擦藥的時間',
    );
    if (time == null) return;
    await _change([..._times!, time.hour * 60 + time.minute]);
    final allowed = await widget.reminders.requestPermission();
    final on = await UserSettingsService().getNotificationsEnabled();
    if (!allowed) {
      _notify('手機沒有允許通知，請到系統設定開啟，否則不會提醒。');
    } else if (!on) {
      _notify('「我的」頁面的提醒通知目前是關閉的，不會提醒。');
    }
  }

  Future<void> _change(List<int> times) async {
    final sorted = times.toSet().toList()..sort();
    await widget.store.saveReminders(widget.wound.id, sorted);
    await _load();
    try {
      await widget.reminders.sync();
    } catch (e) {
      _notify('時間已儲存，但提醒排程失敗：$e');
    }
  }

  Future<void> _done() async {
    await widget.store.addCareLog(widget.wound.id, DateTime.now());
    await _load();
  }

  Future<void> _remove(DateTime at) async {
    await widget.store.removeCareLog(widget.wound.id, at);
    await _load();
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final times = _times;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.wound.label} — 提醒與擦藥')),
      body: times == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('每天提醒時間',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final t in times)
                      InputChip(
                        label: Text(formatMinutes(t)),
                        deleteButtonTooltipMessage: '刪除',
                        onDeleted: () => _change(
                            [for (final other in times) if (other != t) other]),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.add),
                      label: const Text('新增時間'),
                      onPressed: _add,
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _done,
                  icon: const Icon(Icons.check),
                  label: const Text('我剛擦完藥了'),
                ),
                const SizedBox(height: 24),
                VisitReminderTile(
                  caseId: widget.wound.id,
                  store: widget.store,
                  reminders: widget.reminders,
                ),
                const SizedBox(height: 24),
                const Text('擦藥紀錄',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                if (_log.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('還沒有紀錄'),
                  ),
                for (final at in _log)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${at.year}/${at.month}/${at.day} '
                        '${formatMinutes(at.hour * 60 + at.minute)}'),
                    trailing: IconButton(
                      tooltip: '刪除這筆紀錄',
                      icon: const Icon(Icons.close),
                      onPressed: () => _remove(at),
                    ),
                  ),
              ],
            ),
    );
  }
}
