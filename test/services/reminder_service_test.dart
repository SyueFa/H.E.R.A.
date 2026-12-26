import 'package:flutter_test/flutter_test.dart';
import 'package:hera/services/reminder_service.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

void main() {
  test('同一時間的提醒合併，並依時間排序', () {
    final notices = ReminderService.groupByTime([
      (caseId: 'a', label: '左膝', minutes: 1260),
      (caseId: 'a', label: '左膝', minutes: 540),
      (caseId: 'b', label: '右手', minutes: 540),
    ]);
    expect([for (final n in notices) (n.minutes, n.labels.join('、'))],
        [(540, '左膝、右手'), (1260, '左膝')]);
  });

  test('就醫與擦藥提醒的通知編號不會重複', () {
    const last = 24 * 60 - 1;
    expect(ReminderKind.care.idOffset + last,
        lessThan(ReminderKind.visit.idOffset));
  });

  test('今天的時間過了就排到明天，跨月與日光節約也正確', () {
    tz.initializeTimeZones();
    final taipei = tz.getLocation('Asia/Taipei');
    final now = tz.TZDateTime(taipei, 2026, 1, 31, 9);
    expect(ReminderService.nextTime(now, 9 * 60 + 1),
        tz.TZDateTime(taipei, 2026, 1, 31, 9, 1));
    expect(ReminderService.nextTime(now, 9 * 60),
        tz.TZDateTime(taipei, 2026, 2, 1, 9));

    final newYork = tz.getLocation('America/New_York');
    final next = ReminderService.nextTime(
        tz.TZDateTime(newYork, 2026, 3, 7, 10), 9 * 60);
    expect((next.day, next.hour), (8, 9));
  });
}
