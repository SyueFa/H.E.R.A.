import 'dart:math';
import '../models/wound_record.dart';

/// 示範資料要呈現的情境。
enum DemoScenario { healing, watching, worsening }

/// 模型還沒接上時的示範數值。
///
/// 先抽情境再產生對應的數值，讓三種燈號都有機會出現。不能四種顏色各自
/// 取亂數：膿液比例只要大於 0 就會觸發安全網，結果會永遠是紅燈。
class DemoAnalysisService {
  final Random _rand;

  DemoAnalysisService({Random? random}) : _rand = random ?? Random();

  double _between(double min, double max) =>
      min + _rand.nextDouble() * (max - min);

  /// 第一筆紀錄沒有前次面積可比，不會是綠燈。
  (double, TissueComposition) generate({
    double? previousAreaCm2,
    DemoScenario? scenario,
  }) {
    final base = previousAreaCm2 ?? _between(3, 7);

    final double areaFactor, yellow, black, pus;
    switch (scenario ?? _pickScenario()) {
      case DemoScenario.healing:
        areaFactor = _between(0.75, 0.88);
        yellow = _between(2, 12);
        black = _between(0, 10);
        pus = 0;
      case DemoScenario.watching:
        areaFactor = _between(0.96, 1.0);
        yellow = _between(25, 38);
        black = _between(0, 10);
        pus = 0;
      case DemoScenario.worsening:
        areaFactor = _between(1.05, 1.2);
        yellow = _between(20, 40);
        black = _between(5, 20);
        pus = _rand.nextBool() ? _between(3, 15) : 0;
    }

    return (
      (base * areaFactor).clamp(0.1, 30.0),
      TissueComposition(
        redGranulationPct: 100 - yellow - black - pus,
        yellowSloughPct: yellow,
        blackNecrosisPct: black,
        yellowGreenPusPct: pus,
      ),
    );
  }

  DemoScenario _pickScenario() {
    final roll = _rand.nextDouble();
    if (roll < 0.5) return DemoScenario.healing;
    if (roll < 0.8) return DemoScenario.watching;
    return DemoScenario.worsening;
  }
}
