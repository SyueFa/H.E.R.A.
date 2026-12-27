import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/pixel_mask.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/main.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/screens/box_select_screen.dart';
import 'package:hera/screens/case_form_screen.dart';
import 'package:hera/screens/history_screen.dart';
import 'package:hera/screens/mask_edit_screen.dart';
import 'package:hera/screens/symptom_screen.dart';
import 'package:hera/services/android_capture_service.dart';
import 'package:hera/services/assessment_store.dart';
import 'package:hera/services/capture_service.dart';
import 'package:hera/services/sam_segmenter.dart';
import 'package:hera/services/wound_detector.dart';
import 'package:hera/services/wound_pipeline.dart';
import 'package:image/image.dart' as img;

/// 開啟 [screen] 並回傳它 pop 時的結果。
Future<List<Object?>> open(WidgetTester tester, Widget screen) async {
  final results = <Object?>[];
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async => results.add(await Navigator.push<Object?>(
            context, MaterialPageRoute(builder: (_) => screen))),
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return results;
}

bool enabled(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, label)).onPressed !=
    null;

void main() {
  final photo = img.encodeJpg(img.Image(width: 90, height: 120));

  testWidgets('App 啟動時應能正常建置畫面', (tester) async {
    await tester.pumpWidget(const WoundApp());
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);
  });

  testWidgets('勾選急症時顯示就醫警示，而且不能進入拍照', (tester) async {
    await open(
      tester,
      CaseFormScreen(
        store: AssessmentStore(),
        existing: WoundCase(
          id: 'x',
          label: '左膝',
          createdAt: DateTime(2026),
          injuredOn: DateTime(2026),
          type: WoundType.cut,
        ),
      ),
    );
    const next = '下一步：拍健康皮膚';
    expect(enabled(tester, next), false);
    await tester.tap(find.text('以上都沒有'));
    await tester.pump();
    expect(enabled(tester, next), true);

    await tester.tap(find.text(EmergencySign.bleeding.label));
    await tester.pump();
    expect(find.textContaining('請先就醫'), findsOneWidget);
    expect(enabled(tester, next), false);
  });

  testWidgets('症狀問卷沒有回答不能繼續', (tester) async {
    final results = await open(tester, const SymptomScreen());
    expect(enabled(tester, '看結果'), false);
    await tester.tap(find.text('以上都沒有'));
    await tester.pump();
    await tester.tap(find.text(WarningSymptom.pus.label));
    await tester.pump();
    await tester.tap(find.text('看結果'));
    await tester.pumpAndSettle();
    expect(results.single, {WarningSymptom.pus});
  });

  testWidgets('拖曳畫框得到正確的影像座標', (tester) async {
    final results = await open(
        tester, BoxSelectScreen(photo: photo, width: 90, height: 120));
    expect(enabled(tester, '確認'), false);
    final area = tester.getRect(find.byKey(const Key('box-canvas')));
    final scale = area.width / 90;
    final g = await tester.startGesture(area.topLeft + const Offset(20, 30) * scale);
    await g.moveTo(area.topLeft + const Offset(40, 50) * scale);
    await g.moveTo(area.topLeft + const Offset(70, 90) * scale);
    await g.up();
    await tester.pump();
    await tester.tap(find.text('確認'));
    await tester.pumpAndSettle();
    final box = results.single! as PixelRect;
    expect(box.left, closeTo(20, 1));
    expect(box.top, closeTo(30, 1));
    expect(box.right, closeTo(70, 1));
    expect(box.bottom, closeTo(90, 1));
  });

  testWidgets('補上、復原、擦除都作用在正確的位置', (tester) async {
    final auto = PixelMask(90, 120);
    for (var y = 40; y < 60; y++) {
      for (var x = 40; x < 60; x++) {
        auto.set(x, y, true);
      }
    }
    final results =
        await open(tester, MaskEditScreen(photo: photo, automatic: auto));
    final area = tester.getRect(find.byKey(const Key('mask-canvas')));
    Offset at(double x, double y) =>
        area.topLeft + Offset(x, y) * (area.width / 90);

    await tester.tapAt(at(20, 20));
    await tester.pump();
    await tester.tap(find.byTooltip('復原'));
    await tester.pump();
    await tester.tapAt(at(75, 100));
    await tester.tap(find.text('擦除'));
    await tester.pump();
    await tester.tapAt(at(50, 50));
    await tester.pump();
    await tester.tap(find.text('範圍正確，下一步'));
    await tester.pumpAndSettle();
    final mask = (results.single! as MaskEditResult).mask;
    expect(mask.at(20, 20), false);
    expect(mask.at(75, 100), true);
    expect(mask.at(50, 50), false);
    expect(mask.at(41, 41), true);
    expect(auto.at(50, 50), true, reason: '不能改到自動結果');
  });

  testWidgets('點選提示重新切割時保留筆刷修正，復原會連提示點一起退回',
      (tester) async {
    PixelMask block(int left, int right) {
      final m = PixelMask(90, 120);
      for (var y = 40; y < 60; y++) {
        for (var x = left; x < right; x++) {
          m.set(x, y, true);
        }
      }
      return m;
    }

    final calls = <List<SamPoint>>[];
    final results = await open(
      tester,
      MaskEditScreen(
        photo: photo,
        automatic: block(30, 50),
        refine: (points) async {
          calls.add(points);
          return block(30, 50 + 10 * points.length);
        },
      ),
    );
    final area = tester.getRect(find.byKey(const Key('mask-canvas')));
    Offset at(double x, double y) =>
        area.topLeft + Offset(x, y) * (area.width / 90);

    await tester.tap(find.text('補上'));
    await tester.pump();
    await tester.tapAt(at(20, 100));
    await tester.pump();
    await tester.tap(find.text('不是'));
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(at(70, 50));
      await tester.pump();
      await tester.pump();
    }
    expect(calls.last.length, 2);
    expect(calls.last.last.isWound, false);
    expect(calls.last.last.x, closeTo(70, 0.5));

    await tester.tap(find.byTooltip('復原'));
    await tester.pump();
    await tester.tap(find.text('範圍正確，下一步'));
    await tester.pumpAndSettle();
    final result = results.single! as MaskEditResult;
    expect(result.points.length, 1);
    expect(result.mask.at(55, 50), true);
    expect(result.mask.at(65, 50), false);
    expect(result.mask.at(20, 100), true, reason: '筆刷修正要保留');
  });

  testWidgets('自動範圍來自膚色時，點選只改點到的那一塊', (tester) async {
    PixelMask block(int left, int right) {
      final m = PixelMask(90, 120);
      for (var y = 40; y < 60; y++) {
        for (var x = left; x < right; x++) {
          m.set(x, y, true);
        }
      }
      return m;
    }

    // SAM 本來就包含右邊漏掉的部分，點了也不會改變它的輸出。
    final color = block(10, 50), sam = block(20, 70);
    final results = await open(
      tester,
      MaskEditScreen(
        photo: photo,
        automatic: color,
        alternative: sam,
        refine: (points) async => sam,
      ),
    );
    final area = tester.getRect(find.byKey(const Key('mask-canvas')));
    await tester.tapAt(area.topLeft + const Offset(60, 50) * (area.width / 90));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('範圍正確，下一步'));
    await tester.pumpAndSettle();
    final mask = (results.single! as MaskEditResult).mask;
    expect(mask.data, block(10, 70).data, reason: '補上右邊，左邊不能被 SAM 改掉');
  });

  test('SAM 輸入靠左上放置，輸出正確對回照片座標', () {
    final source = img.Image(width: 400, height: 800);
    img.fill(source, color: img.ColorRgb8(10, 20, 30));
    final input = SamSegmenter.prepareInput(img.encodePng(source));
    const plane = 1024 * 1024;
    expect([input[0], input[plane], input[2 * plane]], [10, 20, 30]);
    expect(input[511], 10);
    expect(input[512], 0, reason: '右側補零');

    // 分數圖中 x 32～64、y 64～128 是傷口，對應照片的 100～200、200～400。
    final scores = List<double>.generate(256 * 256, (i) {
      final x = i % 256, y = i ~/ 256;
      return x >= 32 && x < 64 && y >= 64 && y < 128 ? 5 : -5;
    });
    final mask = SamSegmenter.toMask(scores, 400, 800);
    expect(mask.count, closeTo(100 * 200, 400));
    expect(mask.at(150, 300), true);
    expect(mask.at(95, 300), false);
    expect(mask.at(205, 300), false);
  });

  testWidgets('紀錄很多時歷史頁不會超出畫面', (tester) async {
    final many = [
      for (var i = 0; i < 40; i++)
        Assessment(
          id: '$i',
          caseId: 'c',
          measurement: Measurement(
            capturedAt: DateTime(2026, 1, 1 + i),
            area: AreaEstimate(
                method: AreaMethod.pixels,
                pixels: 1000 - i * 20,
                cm2: null,
                reliable: false),
            tissue: const {TissueClass.red: 1},
          ),
          symptoms: const {},
          caveats: const {},
          status: HealingStatus.stagnant,
          reasons: const ['面積跟上次差不多'],
          photoPath: 'missing.jpg',
        ),
    ];
    await open(tester, Scaffold(body: HistoryList(assessments: many)));
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('1000 像素'), 600,
        scrollable: find.byType(Scrollable).first);
  });

  test('定位模型的輸出換算成影像座標，重疊的框只留一個', () {
    // 100×200 的照片放大 3.2 倍，左右各補 160。
    const boxes = [
      [320.0, 320.0, 160.0, 320.0, 0.9],
      [325.0, 320.0, 160.0, 320.0, 0.7],
      [240.0, 600.0, 64.0, 160.0, 0.5],
      [320.0, 100.0, 64.0, 64.0, 0.1],
    ];
    final values = [
      for (var row = 0; row < 5; row++)
        for (final b in boxes) b[row],
    ];
    final found = WoundDetector.parseBoxes(values, [1, 5, 4], 100, 200);
    expect([for (final b in found) (b.left, b.top, b.right, b.bottom)],
        [(25, 50, 75, 150), (15, 162, 35, 200)]);
    expect(() => WoundDetector.parseBoxes(values, [1, 4, 5], 100, 200),
        throwsFormatException);
  });

  test('定位模型的輸入等比例置中，空白補灰色', () {
    final photo = img.Image(width: 100, height: 200)
      ..clear(img.ColorRgb8(255, 0, 0));
    final input =
        WoundDetector.prepareInput(Uint8List.fromList(img.encodePng(photo)));
    const plane = 640 * 640, middle = 320 * 640 + 320, side = 320 * 640 + 10;
    expect(input[middle], 1);
    expect(input[plane + middle], 0);
    expect(input[side], closeTo(114 / 255, 1e-6));
  });

  test('原生相機缺少任何鏡頭資料時不換算面積', () {
    final full = <String, Object?>{
      'torch': ['t'], 'ambientBefore': ['b'], 'ambientAfter': ['a'],
      'distanceCm': 20.0, 'focalLengthMm': 5.0, 'sensorLongSideMm': 6.0,
      'distanceCalibrated': false,
    };
    final shots = AndroidCaptureService.parseShots(full);
    expect(shots.all, ['b', 't', 'a']);
    expect((shots.raw, shots.colorId), (false, CaptureShots.jpegColor));
    expect(shots.geometry!.distanceCm, 20);
    expect(shots.geometry!.distanceCalibrated, false);
    for (final key in ['distanceCm', 'focalLengthMm', 'sensorLongSideMm']) {
      expect(AndroidCaptureService.parseShots({...full, key: null}).geometry,
          isNull);
    }
  });

  test('遮罩存成 PNG 再讀回來不變', () {
    final r = Random(1);
    final mask = PixelMask(37, 21,
        Uint8List.fromList(List.generate(37 * 21, (_) => r.nextInt(2))));
    expect(decodeMask(encodeMask(mask))!.data, mask.data);
  });

  test('從照片檔案到量測結果完整跑一次', () async {
    final dir = Directory.systemTemp.createTempSync('hera_pipe_');
    var n = 0;
    String shot({required bool torch, required bool wound}) {
      final grain = Random(7), noise = Random(n);
      final out = img.Image(width: 1200, height: 1600);
      for (final p in out) {
        final d2 = pow(p.x - 600, 2) + pow(p.y - 800, 2);
        final c = wound && d2 < 200 * 200 ? (165, 45, 40) : (190, 140, 115);
        final k = (torch ? 1.0 : 0.35) * (0.96 + grain.nextDouble() * 0.08);
        int ch(int v) => (v * k + noise.nextInt(3)).round();
        p.setRgb(ch(c.$1), ch(c.$2), ch(c.$3));
      }
      final path = '${dir.path}/${n++}.jpg';
      File(path).writeAsBytesSync(img.encodeJpg(out, quality: 92));
      return path;
    }

    CaptureShots shots(bool wound) => CaptureShots(
          torch: [shot(torch: true, wound: wound), shot(torch: true, wound: wound)],
          ambientBefore: [shot(torch: false, wound: wound)],
          ambientAfter: [shot(torch: false, wound: wound)],
        );
    const pipeline = WoundPipeline();
    final skin = await pipeline.baselineSkin(
        await pipeline.process(shots(false), null),
        force: false);
    final capture = await pipeline.process(shots(true), null);
    expect((capture.width, capture.height), (600, 800));
    const box = PixelRect(170, 270, 430, 530);
    final mask = (await pipeline.segment(capture, box, skin)).mask!;
    expect(mask.count, closeTo(pi * 100 * 100, 1600));
    final m = await pipeline.measure(capture, box, skin, mask);
    expect(m.tissue[TissueClass.red], greaterThan(0.9));
    expect(m.area.cm2, isNull);
    expect(m.skinChanged, false);
    dir.deleteSync(recursive: true);
  });
}
