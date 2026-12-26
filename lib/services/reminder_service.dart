import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'assessment_store.dart';
import 'user_settings_service.dart';

typedef ReminderNotice = ({int minutes, List<String> labels});

enum ReminderKind {
  care(0, '該擦藥了', '擦藥提醒', '每天固定時間提醒擦藥'),
  visit(24 * 60, '記得去看醫生', '就醫提醒', '看過醫生之前，每天提醒一次');

  /// 通知編號是這個數字加上一天中的第幾分鐘，兩種提醒才不會互相蓋掉。
  final int idOffset;
  final String title, channel, description;
  const ReminderKind(
      this.idOffset, this.title, this.channel, this.description);
}

/// 每天固定時間的擦藥與就醫提醒，全部是手機本機排程的通知。
class ReminderService {
  /// iOS 最多保留 64 個排程，預留一些空間。
  static const maxNotices = 60;

  final AssessmentStore store;
  final _settings = UserSettingsService();
  final _plugin = FlutterLocalNotificationsPlugin();
  Future<void>? _starting;
  Future<void> _last = Future.value();

  ReminderService(this.store);

  Future<void> _start() => _starting ??= () async {
        tz.initializeTimeZones();
        await _plugin.initialize(const InitializationSettings(
          android: AndroidInitializationSettings('ic_notification'),
          // 使用者真的設定提醒時才要求權限。
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ));
      }();

  /// 要求通知權限，回傳使用者有沒有同意。
  Future<bool> requestPermission() async {
    await _start();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();
    return await ios?.requestPermissions(alert: true, sound: true) ?? false;
  }

  /// 依資料庫重新排定所有提醒。設定改變、刪除檔案與開啟 App 時呼叫；
  /// 開啟時重排可以處理時區改變。
  Future<void> sync() => _last = _last.catchError((_) {}).then((_) => _sync());

  Future<void> _sync() async {
    await _start();
    await _plugin.cancelAll();
    if (!await _settings.getNotificationsEnabled()) return;
    final visits = groupByTime(await store.getVisitReminders());
    final care = groupByTime(await store.getReminders());
    // 就醫提醒比較重要，數量超過上限時優先保留。
    final notices = [
      for (final n in visits) (kind: ReminderKind.visit, notice: n),
      for (final n in care) (kind: ReminderKind.care, notice: n),
    ];
    if (notices.isEmpty) return;
    final zone = await FlutterTimezone.getLocalTimezone();
    final location = tz.getLocation(zone.identifier);
    final now = tz.TZDateTime.now(location);
    for (final (:kind, notice: n) in notices.take(maxNotices)) {
      await _plugin.zonedSchedule(
        kind.idOffset + n.minutes,
        kind.title,
        n.labels.join('、'),
        nextTime(now, n.minutes),
        NotificationDetails(
          android: AndroidNotificationDetails(
            kind.name,
            kind.channel,
            channelDescription: kind.description,
            importance: Importance.high,
            priority: Priority.high,
            // 鎖定畫面不顯示傷口名稱。
            visibility: NotificationVisibility.private,
          ),
          iOS: const DarwinNotificationDetails(),
        ),
        // 不需要精準鬧鐘權限，可能晚幾分鐘。
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.time,
      );
    }
  }

  /// 同一時間的多個傷口合併成一則通知。
  @visibleForTesting
  static List<ReminderNotice> groupByTime(List<Reminder> reminders) {
    final byTime = <int, List<String>>{};
    for (final r in reminders) {
      (byTime[r.minutes] ??= []).add(r.label);
    }
    final times = byTime.keys.toList()..sort();
    return [for (final t in times) (minutes: t, labels: byTime[t]!)];
  }

  /// 下一次到這個時間的時刻。
  @visibleForTesting
  static tz.TZDateTime nextTime(tz.TZDateTime now, int minutes) {
    tz.TZDateTime on(int day) => tz.TZDateTime(now.location, now.year,
        now.month, day, minutes ~/ 60, minutes % 60);
    final today = on(now.day);
    return today.isAfter(now) ? today : on(now.day + 1);
  }
}
