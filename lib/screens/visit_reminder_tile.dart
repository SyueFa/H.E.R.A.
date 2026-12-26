import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import '../services/assessment_store.dart';
import '../services/reminder_service.dart';
import '../services/user_settings_service.dart';
import 'care_screen.dart' show formatMinutes;

/// 每天提醒去看醫生，直到使用者說已經看過。
class VisitReminderTile extends StatefulWidget {
  final String caseId;
  final AssessmentStore store;
  final ReminderService reminders;
  const VisitReminderTile({
    super.key,
    required this.caseId,
    required this.store,
    required this.reminders,
  });

  @override
  State<VisitReminderTile> createState() => _VisitReminderTileState();
}

class _VisitReminderTileState extends State<VisitReminderTile> {
  bool _loading = true;
  int? _minutes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final all = await widget.store.getVisitReminders();
    if (!mounted) return;
    setState(() {
      _minutes =
          all.where((r) => r.caseId == widget.caseId).firstOrNull?.minutes;
      _loading = false;
    });
  }

  Future<void> _set() async {
    final time = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
      helpText: '每天提醒去看醫生的時間',
    );
    if (time == null) return;
    await _save(time.hour * 60 + time.minute);
    final allowed = await widget.reminders.requestPermission();
    final on = await UserSettingsService().getNotificationsEnabled();
    if (!allowed) {
      _notify('手機沒有允許通知，請到系統設定開啟，否則不會提醒。');
    } else if (!on) {
      _notify('「我的」頁面的提醒通知目前是關閉的，不會提醒。');
    }
  }

  Future<void> _save(int? minutes) async {
    await widget.store.saveVisitReminder(widget.caseId, minutes);
    await _load();
    try {
      await widget.reminders.sync();
    } catch (e) {
      _notify('已儲存，但提醒排程失敗：$e');
    }
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final minutes = _minutes;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.local_hospital, color: AppTheme.bad),
        title: Text(minutes == null
            ? '提醒我去看醫生'
            : '每天 ${formatMinutes(minutes)} 提醒看醫生'),
        subtitle: Text(
            minutes == null ? '每天提醒一次，直到你看過醫生' : '看過醫生後，按右邊停止提醒'),
        trailing: minutes == null
            ? const Icon(Icons.chevron_right)
            : TextButton(
                onPressed: () => _save(null), child: const Text('看過了')),
        onTap: _loading ? null : _set,
      ),
    );
  }
}
