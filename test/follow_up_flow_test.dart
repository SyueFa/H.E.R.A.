import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/color_math.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/screens/follow_up_flow.dart';
import 'package:hera/services/android_capture_service.dart';
import 'package:hera/services/assessment_store.dart';
import 'package:hera/services/reminder_service.dart';
import 'package:hera/services/sam_segmenter.dart';
import 'package:hera/services/wound_detector.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const w = 300, h = 400;
const skin = (190, 140, 115), reddened = (200, 80, 75), wound = (165, 45, 40);

void main() {
  testWidgets('周圍膚色改變選重拍，會直接回到相機並完成紀錄', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final dir = Directory.systemTemp.createTempSync('hera_flow_');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    SharedPreferences.setMockInitialValues(
        {'advanced_camera': true, 'camera_checked_phone': 'a/b'});

    var n = 0;
    String shot((int, int, int) around, {required bool torch}) {
      final grain = Random(7);
      final out = img.Image(width: w, height: h);
      for (final p in out) {
        final d2 = pow(p.x - w / 2, 2) + pow(p.y - h / 2, 2);
        final c = d2 < 40 * 40 ? wound : around;
        final k = (torch ? 1.0 : 0.35) * (0.96 + grain.nextDouble() * 0.08);
        p.setRgb((c.$1 * k).round(), (c.$2 * k).round(), (c.$3 * k).round());
      }
      final path = '${dir.path}/${n++}.jpg';
      File(path).writeAsBytesSync(img.encodeJpg(out, quality: 95));
      return path;
    }

    var captures = 0;
    tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.path)
      ..setMockMethodCallHandler(
          const MethodChannel('hera/depth'), (_) async => false)
      ..setMockMethodCallHandler(AndroidCaptureService.channel, (call) async {
        switch (call.method) {
          case 'capabilities':
            return {'phone': 'a/b'};
          case 'open':
            return {'textureId': 1, 'width': w, 'height': h};
          case 'capture':
            // 第一次周圍偏紅，第二次正常。
            final around = captures++ == 0 ? reddened : skin;
            return {
              'torch': [shot(around, torch: true)],
              'ambientBefore': [shot(around, torch: false)],
              'ambientAfter': [shot(around, torch: false)],
            };
          default:
            return null;
        }
      });

    // 補光差分後的健康皮膚：補光照片減去 0.35 倍亮度的無補光照片。
    double lit(int v) =>
        srgbToLinear(v / 255) - srgbToLinear(v * 0.35 / 255);
    final store = AssessmentStore();
    final c = WoundCase(
      id: 'c1',
      label: '左膝',
      createdAt: DateTime(2026),
      injuredOn: DateTime.now(),
      type: WoundType.abrasion,
      baselineSkin: (r: lit(skin.$1), g: lit(skin.$2), b: lit(skin.$3)),
    );
    await tester.runAsync(() => store.saveCase(c));
    final flow = FollowUpFlow(
      store: store,
      detector: WoundDetector(),
      sam: SamSegmenter(),
      reminders: ReminderService(store),
    );
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => flow.run(context, c),
          child: const Text('open'),
        ),
      ),
    ));

    // 影像運算與資料庫都是真的，要讓實際時間前進。
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 300 && finder.evaluate().isEmpty; i++) {
        await tester
            .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsOneWidget);
      // 等換頁動畫結束。
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> tapWhenReady(String label) async {
      await waitFor(find.text(label));
      await tester.tap(find.text(label));
      await tester.pump();
    }

    Future<void> shootAndBox() async {
      await waitFor(find.byType(Texture));
      await tapWhenReady('拍照');
      await waitFor(find.byKey(const Key('box-canvas')));
      final area = tester.getRect(find.byKey(const Key('box-canvas')));
      final scale = area.width / w;
      final g = await tester
          .startGesture(area.topLeft + const Offset(100, 150) * scale);
      await g.moveTo(area.topLeft + const Offset(150, 200) * scale);
      await g.moveTo(area.topLeft + const Offset(200, 250) * scale);
      await g.up();
      await tester.pump();
      await tapWhenReady('確認');
    }

    await tester.tap(find.text('open'));
    await shootAndBox();
    await waitFor(find.text('周圍皮膚的顏色變了'));
    await tapWhenReady('重拍');

    await waitFor(find.textContaining('請重拍：'));
    expect(await tester.runAsync(() => store.getAssessments('c1')), isEmpty);
    await shootAndBox();
    await tapWhenReady('範圍正確，下一步');
    await tapWhenReady('以上都沒有');
    await tapWhenReady('看結果');
    await waitFor(find.text('判讀結果'));

    expect(captures, 2);
    final saved = await tester.runAsync(() => store.getAssessments('c1'));
    expect(saved!.single.caveats, isNot(contains(Caveat.surroundingSkinChanged)));
    expect(saved.single.measurement.area.pixels,
        closeTo(pi * 40 * 40, pi * 40 * 40 * 0.1));
    debugDefaultTargetPlatformOverride = null;
    // Windows 不能刪除還開著的資料庫。
    await tester.runAsync(() async {
      await (await openDatabase('${dir.path}/${AssessmentStore.fileName}'))
          .close();
      await dir.delete(recursive: true);
    });
  });
}
