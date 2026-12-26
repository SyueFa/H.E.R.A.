import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/body/body_location.dart';
import 'package:hera/body/body_mesh.dart';
import 'package:hera/body/body_viewer.dart';
import 'package:hera/screens/body_screens.dart';

void main() {
  const w = 400.0, h = 800.0;

  /// 從 [view] 看過去，點在模型座標 (x, y) 附近。
  BodyLocation? tapAt(BodyView view, double x, double y) {
    final s = view.project((x: x, y: y, z: 0), w, h);
    return view.pick(s.x, s.y, w, h);
  }

  test('左右以受傷的人自己為準，正面看時左手在畫面右邊', () {
    const front = BodyView();
    expect(tapAt(front, 0.29, 0.78)!.part, BodyPart.leftHand);
    expect(front.project((x: 0.29, y: 0.78, z: 0), w, h).x, greaterThan(w / 2));
    expect(tapAt(front, -0.1, 0.52)!.label, '右膝');
    expect(tapAt(front, 0, 1.63)!.label, '臉部');
    expect(tapAt(front, 0, 1.11)!.label, '腹部');
    expect(front.pick(2, 2, w, h), isNull);
  });

  test('從背面看會選到背面', () {
    const back = BodyView(yaw: 3.1416);
    expect(tapAt(back, 0, 1.3)!.label, '上背部');
    expect(tapAt(back, 0.1, 0.36)!.label, '左小腿後側');
    // 從背面看，左手在畫面左邊。
    expect(back.project((x: 0.29, y: 0.78, z: 0), w, h).x, lessThan(w / 2));
  });

  test('從側面看會選到靠近使用者的那一側', () {
    expect(tapAt(const BodyView(yaw: -1.5708), 0, 1.0)!.part.label,
        startsWith('左'));
    expect(tapAt(const BodyView(yaw: 1.5708), 0, 1.0)!.part.label,
        startsWith('右'));
  });

  test('每個部位都點得到', () {
    final found = <BodyPart>{};
    for (final yaw in [0.0, -1.5708, 3.1416, 1.5708]) {
      final view = BodyView(yaw: yaw);
      for (var y = 5.0; y < h; y += 10) {
        for (var x = 100.0; x < 300; x += 8) {
          final hit = view.pick(x, y, w, h);
          if (hit != null) found.add(hit.part);
        }
      }
    }
    expect(found, BodyPart.values.toSet());
  });

  test('選到的位置存取後不變，轉到背面時不顯示', () {
    const front = BodyView();
    final at = tapAt(front, 0.1, 0.52)!;
    final again = BodyLocation.fromJson(at.toJson().cast<String, dynamic>());
    expect((again.part, again.point, again.label), (at.part, at.point, '左膝'));
    expect(front.isVisible(at, w, h), true);
    expect(const BodyView(yaw: 3.1416).isVisible(at, w, h), false);
  });

  testWidgets('點選後才能確認，並回傳位置', (tester) async {
    BodyLocation? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await Navigator.push(
              context,
              MaterialPageRoute<BodyLocation>(
                  builder: (_) => const BodyPickScreen())),
          child: const Text('開啟'),
        ),
      ),
    ));
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    final button = find.byType(FilledButton);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    final area = tester.getRect(find.byKey(const Key('body-canvas')));
    final s = const BodyView()
        .project((x: 0, y: 1.3, z: 0), area.width, area.height);
    await tester.tapAt(area.topLeft + Offset(s.x, s.y));
    await tester.pumpAndSettle();
    expect(find.text('確認：胸部'), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(result!.part, BodyPart.chest);
  });

  // 設定 BODY_PREVIEW 時輸出圖片，方便用眼睛檢查外觀。
  test('輸出預覽圖', () async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(Colors.white, BlendMode.src);
    for (final (i, yaw) in [0.0, 0.7, -1.5708, 3.1416].indexed) {
      canvas.save();
      canvas.translate(i * w, 0);
      BodyPainter(BodyView(yaw: yaw), [
        (location: tapAt(const BodyView(), 0.1, 0.52)!, color: Colors.red),
      ]).paint(canvas, const Size(w, h));
      canvas.restore();
    }
    final image = await recorder.endRecording().toImage(w.toInt() * 4, h.toInt());
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(Platform.environment['BODY_PREVIEW']!)
        .writeAsBytesSync(png!.buffer.asUint8List());
  }, skip: Platform.environment['BODY_PREVIEW'] == null);
}
