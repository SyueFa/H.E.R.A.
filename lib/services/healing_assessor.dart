import '../imaging/area_estimation.dart';
import '../imaging/tissue_analysis.dart';
import '../models/assessment.dart';
import '../models/questionnaire.dart';
import '../models/healing_status.dart';

typedef Verdict = ({HealingStatus status, List<String> reasons});

/// 急性外傷的燈號判定：問卷警訊優先，其次看跟前幾次相比的趨勢。
///
/// 單張照片的深色多半是結痂、黃色多半是早期纖維蛋白，都可能是正常癒合，
/// 所以不會只憑一張照片的顏色判紅燈。
///
/// ⚠️ 自行設計的規則，不是醫療量表。以下門檻都是暫定值，待專業人員確認。
class HealingAssessor {
  /// 面積變化在這個比例內視為量測誤差。
  static const areaNoise = 0.10;

  /// 顏色比例變化在這個範圍內視為量測誤差。
  static const tissueNoise = 0.05;
  static const scabOverdueDays = 10;
  static const scabMinRatio = 0.30;

  /// [history] 是同一個傷口先前的量測，順序不拘。
  Verdict assess({
    required Measurement current,
    required List<Measurement> history,
    required DateTime injuredOn,
    required Set<WarningSymptom> symptoms,
    bool surroundingSkinChanged = false,
  }) {
    final red = <String>[
      for (final s in WarningSymptom.values)
        if (symptoms.contains(s)) '問卷：${s.label}',
    ];

    final past = [...history]
      ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
    final comparable =
        past.where((m) => _area(m, current.area.method) != null).toList();
    final areas = [
      for (final m in [...comparable, current])
        _area(m, current.area.method)!,
    ];
    final yellows = [
      for (final m in [...past, current]) m.ratio(TissueClass.yellow),
    ];

    if (_roseTwice(areas, (prev, next) => next > prev * (1 + areaNoise))) {
      red.add('面積連續兩次變大');
    }
    if (_roseTwice(yellows, (prev, next) => next - prev > tissueNoise)) {
      red.add('黃色區域連續兩次增加');
    }
    final days = _daysBetween(injuredOn, current.capturedAt);
    if (days > scabOverdueDays &&
        current.ratio(TissueClass.dark) >= scabMinRatio) {
      red.add('受傷第 $days 天，深色結痂仍未脫落');
    }
    if (red.isNotEmpty) {
      return (status: HealingStatus.deteriorating, reasons: red);
    }

    if (comparable.isEmpty) {
      return (
        status: HealingStatus.stagnant,
        reasons: ['第一次紀錄，還沒有資料可以比較'],
      );
    }
    final previous = comparable.last;
    final change = areas.last / areas[areas.length - 2] - 1;
    final pinkNow = current.ratio(TissueClass.pink);
    final pinkBefore = previous.ratio(TissueClass.pink);
    final shrinking = change < -areaNoise;
    final turningPink = pinkNow - pinkBefore > tissueNoise ||
        (pinkNow >= 0.5 && pinkNow >= pinkBefore - tissueNoise);

    if (shrinking && turningPink && !surroundingSkinChanged) {
      return (
        status: HealingStatus.good,
        reasons: ['面積縮小 ${(-change * 100).round()}%', '顏色往粉紅色新生皮膚變化'],
      );
    }
    return (
      status: HealingStatus.stagnant,
      reasons: [
        if (surroundingSkinChanged) '傷口周圍膚色改變，先持續觀察',
        if (change > areaNoise)
          '面積比上次大 ${(change * 100).round()}%，請再追蹤一次確認'
        else if (shrinking)
          '面積縮小 ${(-change * 100).round()}%，顏色還沒明顯變化'
        else
          '面積跟上次差不多',
      ],
    );
  }

  /// 面積只能跟同一種計算方式比較。
  double? _area(Measurement m, AreaMethod method) {
    if (m.area.method != method) return null;
    final value =
        method == AreaMethod.pixels ? m.area.pixels.toDouble() : m.area.cm2;
    return value != null && value > 0 ? value : null;
  }

  bool _roseTwice(List<double> v, bool Function(double prev, double next) up) {
    final n = v.length;
    return n >= 3 && up(v[n - 3], v[n - 2]) && up(v[n - 2], v[n - 1]);
  }

  int _daysBetween(DateTime from, DateTime to) =>
      DateTime.utc(to.year, to.month, to.day)
          .difference(DateTime.utc(from.year, from.month, from.day))
          .inDays;
}
