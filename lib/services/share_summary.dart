import 'dart:convert';
import '../imaging/tissue_analysis.dart';
import '../models/assessment.dart';
import '../models/healing_status.dart';

/// 放進 QR Code 的文字摘要，不含照片。
abstract final class ShareSummary {
  /// 內容太長會讓 QR Code 太密、掃不到。中文一個字佔 3 個位元組。
  static const maxBytes = 600;

  static const _status = {
    HealingStatus.good: '正常好轉',
    HealingStatus.stagnant: '繼續觀察',
    HealingStatus.deteriorating: '建議就醫',
  };

  /// [records] 由舊到新。放不下時省略較舊的紀錄。
  static String build(WoundCase wound, List<Assessment> records) {
    final head = [
      '【傷口紀錄】${_short(wound.label)}',
      [
        if (wound.location != null) '位置 ${wound.location!.label}',
        if (wound.type != null) wound.type!.label,
        if (wound.injuredOn != null) '${_date(wound.injuredOn!)} 受傷',
      ].join('，'),
    ].where((line) => line.isNotEmpty).join('\n');
    const foot = '由 H.E.R.A. App 產生，僅供參考，不是醫療診斷。';
    final lines = <String>[];
    String join(int omitted) => [
          head,
          ...lines,
          if (omitted > 0) '（另有較早的 $omitted 筆）',
          foot,
        ].join('\n');

    for (final a in records.reversed) {
      lines.add(_line(a));
      if (utf8.encode(join(records.length)).length > maxBytes) {
        lines.removeLast();
        break;
      }
    }
    return join(records.length - lines.length);
  }

  static String _line(Assessment a) {
    final m = a.measurement;
    final area = m.depthCm2 ?? m.area.cm2;
    int percent(TissueClass c) => (m.ratio(c) * 100).round();
    return [
      '${_date(m.capturedAt)} ${_status[a.status]}',
      if (area != null) '${area.toStringAsFixed(1)}cm²',
      if (percent(TissueClass.yellow) > 0) '黃${percent(TissueClass.yellow)}%',
      if (percent(TissueClass.dark) > 0) '深${percent(TissueClass.dark)}%',
      if (a.symptoms.isNotEmpty) a.symptoms.map((s) => s.label).join('、'),
    ].join(' ');
  }

  static String _short(String text) {
    final all = text.runes;
    return all.length <= 20
        ? text
        : '${String.fromCharCodes(all.take(20))}…';
  }

  static String _date(DateTime d) => '${d.year}/${d.month}/${d.day}';
}
