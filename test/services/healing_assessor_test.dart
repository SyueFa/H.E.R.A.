import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/services/healing_assessor.dart';

final injury = DateTime(2026, 1, 1, 22);

Measurement at(int day, double area,
        {double pink = 0, double yellow = 0, double dark = 0, bool cm = false}) =>
    Measurement(
      capturedAt: DateTime(2026, 1, 1 + day, 8),
      area: AreaEstimate(
        method: cm ? AreaMethod.distance : AreaMethod.pixels,
        pixels: area.round(),
        cm2: cm ? area : null,
        reliable: cm,
      ),
      tissue: {
        TissueClass.pink: pink,
        TissueClass.yellow: yellow,
        TissueClass.dark: dark,
        TissueClass.red: 1 - pink - yellow - dark,
      },
    );

Verdict judge(List<Measurement> all,
        {Set<WarningSymptom> symptoms = const {}, bool skinChanged = false}) =>
    HealingAssessor().assess(
      current: all.last,
      history: all.sublist(0, all.length - 1),
      injuredOn: injury,
      symptoms: symptoms,
      surroundingSkinChanged: skinChanged,
    );

void main() {
  test('任何一項問卷警訊都是紅燈，就算照片在好轉', () {
    for (final s in WarningSymptom.values) {
      final v = judge([at(1, 1000), at(3, 500, pink: 0.8)], symptoms: {s});
      expect(v.status, HealingStatus.deteriorating);
      expect(v.reasons.single, contains(s.label));
    }
  });

  test('第一次紀錄是黃燈，深色或黃色再多也不會是紅燈', () {
    expect(judge([at(1, 1000, dark: 0.9)]).status, HealingStatus.stagnant);
    expect(judge([at(1, 1000, yellow: 0.9)]).status, HealingStatus.stagnant);
  });

  test('面積縮小且變粉紅是綠燈', () {
    expect(judge([at(1, 1000, pink: 0.1), at(3, 700, pink: 0.4)]).status,
        HealingStatus.good);
    expect(judge([at(1, 1000), at(3, 700)]).status, HealingStatus.stagnant);
  });

  test('面積變大一次先觀察，連續兩次才是紅燈', () {
    expect(judge([at(1, 1000), at(2, 1300)]).status, HealingStatus.stagnant);
    expect(judge([at(1, 1000), at(2, 1300), at(3, 1600)]).status,
        HealingStatus.deteriorating);
  });

  test('量測誤差範圍內的變化不算變大', () {
    expect(judge([at(1, 1000), at(2, 1050), at(3, 1100)]).status,
        HealingStatus.stagnant);
  });

  test('黃色連續增加是紅燈', () {
    expect(
        judge([at(1, 1000, yellow: .1), at(2, 1000, yellow: .2), at(3, 1000, yellow: .3)])
            .status,
        HealingStatus.deteriorating);
  });

  test('結痂第 10 天還正常，第 11 天才是紅燈', () {
    expect(judge([at(10, 1000, dark: 0.6)]).status, HealingStatus.stagnant);
    expect(judge([at(11, 1000, dark: 0.6)]).status, HealingStatus.deteriorating);
    expect(judge([at(11, 1000, dark: 0.1)]).status, HealingStatus.stagnant);
  });

  test('不同計算方式的面積不互相比較', () {
    expect(judge([at(1, 1000), at(3, 2, cm: true, pink: 0.8)]).status,
        HealingStatus.stagnant);
  });

  test('周圍膚色改變時不給綠燈', () {
    final v = judge([at(1, 1000, pink: 0.1), at(3, 700, pink: 0.4)],
        skinChanged: true);
    expect(v.status, HealingStatus.stagnant);
  });

  test('歷史紀錄的順序不影響結果', () {
    expect(
        judge([at(2, 1300), at(1, 1000), at(3, 1600)]).status,
        HealingStatus.deteriorating);
  });

  group('AR 量測', () {
    test('兩次都有 AR 量測時用它比較', () {
      final v = judge([
        at(1, 5, cm: true).withDepth(6),
        at(3, 5, cm: true, pink: 0.6).withDepth(4),
      ]);
      expect(v.status, HealingStatus.good);
      expect(v.reasons.first, '面積縮小 33%');
    });

    test('只有這次有 AR 量測時，仍跟上次用同一種方法比較', () {
      final v = judge([
        at(1, 5, cm: true),
        at(3, 5, cm: true, pink: 0.6).withDepth(2),
      ]);
      expect(v.status, HealingStatus.stagnant);
      expect(v.reasons.single, '面積跟上次差不多');
    });

    test('改用 AR 後，不會漏掉原本方法已經看到的連續變大', () {
      final v = judge([
        at(1, 4, cm: true),
        at(3, 5, cm: true).withDepth(5),
        at(5, 6, cm: true).withDepth(5),
      ]);
      expect(v.reasons, ['面積連續兩次變大']);
    });
  });
}
