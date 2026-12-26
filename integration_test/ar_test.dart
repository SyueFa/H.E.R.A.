import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/depth_area.dart';
import 'package:hera/services/capture_service.dart';
import 'package:hera/services/depth_scanner.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';

/// 在裝了 ARCore 的 Android 模擬器或實機上執行，要先授予相機權限。
///
/// 模擬器不支援深度，所以這裡檢查深度以外的每個步驟。
/// 深度與面積的準確度只能在實機上驗證。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('沒有深度的裝置會說明原因，有深度就能開啟', (tester) async {
    expect(await DepthScanner.isSupported(), true);
    final scanner = DepthScanner();
    try {
      await scanner.open();
      debugPrint('這個裝置支援深度');
    } on CaptureException catch (e) {
      expect(e.message, contains('不支援深度'));
    }
    await scanner.close();
  });

  testWidgets('AR 畫面會更新，能拍照並重新開啟', (tester) async {
    for (var round = 0; round < 2; round++) {
      final scanner = DepthScanner();
      final preview = await scanner.open(depth: false);
      final key = GlobalKey();
      await tester.pumpWidget(Center(
        child: RepaintBoundary(
          key: key,
          child: AspectRatio(
              aspectRatio: preview.aspect,
              child: Texture(textureId: preview.textureId)),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(scanner.failure.value, isNull);

      // 可能要換過幾個相機設定才能拍照。
      DepthPhoto? taken;
      for (var i = 0; i < 6 && taken == null; i++) {
        try {
          taken = await scanner.snap();
        } on CaptureException catch (e) {
          debugPrint('第 ${i + 1} 次拍照：${e.message}');
          await tester.pump(const Duration(milliseconds: 500));
        }
      }
      expect(scanner.failure.value, isNull);
      expect(taken, isNotNull, reason: '一直拍不到照片');
      final photo = taken!;
      final image = img.decodeJpg(photo.photo)!;
      expect((image.width, image.height), (photo.width, photo.height));
      expect(colors(image), greaterThan(20), reason: '照片不能是單一顏色');
      expect(photo.fx, greaterThan(0));
      expect(photo.fy, closeTo(photo.fx, photo.fx * 0.02),
          reason: '橫向與直向焦距應該相近，差太多代表照片尺寸對不上');
      expect(photo.cx, closeTo(photo.width / 2, photo.width * 0.2));
      expect(photo.cy, closeTo(photo.height / 2, photo.height * 0.2));

      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final shown = await boundary.toImage();
      final raw = (await shown.toByteData())!;
      final screen = img.Image.fromBytes(
          width: shown.width, height: shown.height,
          bytes: raw.buffer, numChannels: 4);
      debugPrint('AR 照片 ${photo.width}×${photo.height}，'
          '預覽顏色數 ${colors(screen)}');
      expect(colors(screen), greaterThan(20), reason: '預覽不能是空白');

      // 掃描通常要花十幾秒，持續一段時間後仍要能拍照。
      if (round == 0) {
        for (var i = 0; i < 24; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(scanner.failure.value, isNull);
        await scanner.snap();
      }
      await scanner.close();
    }
  });
}

/// 粗略的顏色數量，用來分辨有沒有畫面。
int colors(img.Image image) => {
      for (final p in image)
        (p.r ~/ 16) * 256 + (p.g ~/ 16) * 16 + p.b ~/ 16,
    }.length;
