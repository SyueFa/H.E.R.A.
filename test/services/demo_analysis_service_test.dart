import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/models/wound_record.dart';
import 'package:hera/services/decision_service.dart';
import 'package:hera/services/demo_analysis_service.dart';

void main() {
  final demo = DemoAnalysisService(random: Random(1));

  HealingStatus statusOf({DemoScenario? scenario, double? previous = 5}) {
    final (area, tissue) =
        demo.generate(previousAreaCm2: previous, scenario: scenario);
    final sum = tissue.redGranulationPct +
        tissue.yellowSloughPct +
        tissue.blackNecrosisPct +
        tissue.yellowGreenPusPct;
    expect(sum, closeTo(100, 1e-9));
    return DecisionService()
        .decide(
          areaCm2: area,
          areaChangePct: AreaCalculationService()
              .areaChangePct(previousAreaCm2: previous, currentAreaCm2: area),
          tissue: tissue,
        )
        .status;
  }

  const expected = {
    DemoScenario.healing: HealingStatus.good,
    DemoScenario.watching: HealingStatus.stagnant,
    DemoScenario.worsening: HealingStatus.deteriorating,
  };
  expected.forEach((scenario, status) {
    test('${scenario.name} 情境一定得到 ${status.name}', () {
      for (var i = 0; i < 500; i++) {
        expect(statusOf(scenario: scenario), status);
      }
    });
  });

  test('隨機情境時三種燈號都會出現', () {
    final seen = {for (var i = 0; i < 200; i++) statusOf()};
    expect(seen, HealingStatus.values.toSet());
  });

  test('第一筆紀錄不會是良好', () {
    for (var i = 0; i < 200; i++) {
      expect(statusOf(previous: null), isNot(HealingStatus.good));
    }
  });
}
