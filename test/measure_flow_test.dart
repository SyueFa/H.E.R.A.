import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/color_math.dart';
import 'package:hera/imaging/linear_image.dart';
import 'package:hera/imaging/pixel_mask.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/imaging/torch_capture.dart';
import 'package:hera/screens/box_select_screen.dart';
import 'package:hera/screens/mask_edit_screen.dart';
import 'package:hera/screens/measure_flow.dart';
import 'package:hera/services/sam_segmenter.dart';
import 'package:hera/services/wound_pipeline.dart';
import 'package:image/image.dart' as img;

const w = 90, h = 120;
const box = PixelRect(20, 30, 70, 90);

PixelMask block(PixelRect r) {
  final m = PixelMask(w, h);
  for (var y = r.top; y < r.bottom; y++) {
    for (var x = r.left; x < r.right; x++) {
      m.set(x, y, true);
    }
  }
  return m;
}

/// 依序執行事先排好的結果，並記下每次收到的範圍。
class FakePipeline extends WoundPipeline {
  final List<SegmentResult Function()> segments;
  final List<bool Function()> measures;
  final measured = <PixelMask>[];
  FakePipeline({required this.segments, required this.measures});

  @override
  Future<SegmentResult> segment(
          ProcessedCapture capture, PixelRect box, Rgb baselineSkin) async =>
      segments.removeAt(0)();

  @override
  Future<WoundMeasurement> measure(ProcessedCapture capture, PixelRect box,
      Rgb baselineSkin, PixelMask mask) async {
    measured.add(mask);
    return (
      skinChanged: measures.removeAt(0)(),
      area: estimateArea(maskPixels: mask.count, imageLongSide: h),
      tissue: const {TissueClass.red: 1.0},
    );
  }
}

Never retake(RetakeReason reason) => throw RetakeException(reason);

void main() {
  final wound = block(const PixelRect(35, 45, 55, 75));
  SegmentResult found({bool skinChanged = false}) =>
      (mask: wound, skinChanged: skinChanged);

  /// 執行流程並回傳結果：成功是 [MeasuredWound]，需要新照片時是原因。
  Future<List<Object?>> start(WidgetTester tester, FakePipeline pipeline,
      {SamCut? sam}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final results = <Object?>[];
    final capture = ProcessedCapture(
      CaptureResult(
        torchOnly: LinearImage(w, h),
        excluded: PixelMask(w, h),
        torchRatio: 1,
        flatFieldApplied: false,
      ),
      Uint8List.fromList(img.encodeJpg(img.Image(width: w, height: h))),
    );
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            try {
              results.add(await measureWound(
                context,
                capture: capture,
                baselineSkin: (r: 0.5, g: 0.3, b: 0.2),
                sam: Future.value(sam),
                detected: const [box],
                pipeline: pipeline,
              ));
            } on RetakeException catch (e) {
              results.add(e.reason);
            }
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return results;
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> paint(WidgetTester tester, double x, double y) async {
    await tap(tester, '補上');
    final area = tester.getRect(find.byKey(const Key('mask-canvas')));
    await tester
        .tapAt(area.topLeft + Offset(x, y) * (area.width / w));
    await tester.pumpAndSettle();
  }

  const next = '範圍正確，下一步';
  const proceed = '皮膚真的變色，繼續';

  testWidgets('沒有問題時不會多問', (tester) async {
    final results = await start(
        tester, FakePipeline(segments: [found], measures: [() => false]));
    await tap(tester, '確認');
    await tap(tester, next);
    expect((results.single! as MeasuredWound).edited.mask.data, wound.data);
  });

  testWidgets('預設用膚色的結果，跟 SAM 差很多時提醒並可切換', (tester) async {
    final other = block(const PixelRect(20, 30, 70, 90));
    final results = await start(
        tester, FakePipeline(segments: [found], measures: [() => false]),
        sam: (box, [points = const []]) async => other);
    await tap(tester, '確認');
    final screen = tester.widget<MaskEditScreen>(find.byType(MaskEditScreen));
    expect(screen.automatic.data, wound.data);
    expect(find.textContaining('請特別確認'), findsOneWidget);
    await tap(tester, '改用 SAM 的結果');
    await tap(tester, next);
    expect((results.single! as MeasuredWound).edited.mask.data, other.data);
  });

  testWidgets('周圍膚色改變：確認後繼續，而且只問一次', (tester) async {
    final results = await start(
        tester,
        FakePipeline(
            segments: [() => found(skinChanged: true)],
            measures: [() => true]));
    await tap(tester, '確認');
    expect(find.text('周圍皮膚的顏色變了'), findsOneWidget);
    await tap(tester, proceed);
    await tap(tester, next);
    expect((results.single! as MeasuredWound).measured.skinChanged, true);
  });

  testWidgets('周圍膚色改變：可以重新框選，原本的框還在', (tester) async {
    final results = await start(
        tester,
        FakePipeline(
            segments: [() => found(skinChanged: true), found],
            measures: [() => false]));
    await tap(tester, '確認');
    await tap(tester, '重新框選');
    expect(tester.widget<BoxSelectScreen>(find.byType(BoxSelectScreen)).initial,
        box);
    await tap(tester, '確認');
    await tap(tester, next);
    expect((results.single! as MeasuredWound).box, box);
  });

  testWidgets('周圍膚色改變：選重拍會要求新照片', (tester) async {
    final results = await start(
        tester,
        FakePipeline(
            segments: [() => found(skinChanged: true)], measures: []));
    await tap(tester, '確認');
    await tap(tester, '重拍');
    expect(results.single, RetakeReason.skinChanged);
  });

  testWidgets('確認範圍後才發現膚色改變，也會問', (tester) async {
    final results = await start(
        tester, FakePipeline(segments: [found], measures: [() => true]));
    await tap(tester, '確認');
    await tap(tester, next);
    expect(results, isEmpty);
    await tap(tester, proceed);
    expect(results.single, isA<MeasuredWound>());
  });

  testWidgets('周圍皮膚太少時回到框選，不會中止', (tester) async {
    final results = await start(
        tester,
        FakePipeline(
            segments: [() => retake(RetakeReason.noSkinAround), found],
            measures: [() => false]));
    await tap(tester, '確認');
    await tap(tester, '重新框選');
    await tap(tester, '確認');
    await tap(tester, next);
    expect(results.single, isA<MeasuredWound>());
  });

  testWidgets('反光太多時可以回去調整，筆刷與提示點都保留', (tester) async {
    final pipeline = FakePipeline(
        segments: [found],
        measures: [() => retake(RetakeReason.woundGlare), () => false]);
    final calls = <List<SamPoint>>[];
    final results = await start(tester, pipeline,
        sam: (box, [points = const []]) async {
      calls.add(points);
      return wound;
    });
    await tap(tester, '確認');
    final canvas = tester.getRect(find.byKey(const Key('mask-canvas')));
    await tester.tapAt(canvas.center);
    await tester.pumpAndSettle();
    await paint(tester, 15, 100);
    await tap(tester, next);
    expect(find.textContaining('反光太多'), findsOneWidget);

    await tap(tester, '調整範圍');
    expect(find.byType(MaskEditScreen), findsOneWidget);
    await tap(tester, next);
    final edited = (results.single! as MeasuredWound).edited;
    expect(edited.mask.at(15, 100), true);
    expect(edited.points.length, 1);
    expect(pipeline.measured.last.data, pipeline.measured.first.data);
    expect(calls.last.length, 1);
  });

  testWidgets('反光太多時選重拍會要求新照片', (tester) async {
    final results = await start(
        tester,
        FakePipeline(
            segments: [found],
            measures: [() => retake(RetakeReason.woundGlare)]));
    await tap(tester, '確認');
    await tap(tester, next);
    await tap(tester, '重拍');
    expect(results.single, RetakeReason.woundGlare);
  });
}
