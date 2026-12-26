import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/pixel_mask.dart';
import 'package:hera/services/android_capture_service.dart';
import 'package:hera/services/sam_segmenter.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';

/// 在 Android 模擬器或實機上執行，檢查原生功能真的能動。
/// 執行前要先授予相機權限。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('原生相機能開啟、預覽、連拍、重新開啟', (tester) async {
    final capabilities = await CameraCapabilities.load();
    debugPrint('${capabilities.features} ${capabilities.distance}');

    final camera = AndroidCaptureService();
    for (var round = 0; round < 2; round++) {
      await camera.open();
      await tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: camera.preview())));
      await tester.pump(const Duration(seconds: 1));

      final shots = await camera.capture();
      expect(shots.torch, hasLength(3));
      expect(shots.ambientBefore, hasLength(2));
      expect(shots.ambientAfter, hasLength(1));
      for (final path in shots.all) {
        final photo = img.decodeJpg(await File(path).readAsBytes())!;
        expect(img.bakeOrientation(photo).height,
            greaterThan(img.bakeOrientation(photo).width));
        await File(path).delete();
      }
      await camera.close();
    }
  });

  testWidgets('SAM 能在裝置上切出明顯的目標', (tester) async {
    final photo = img.Image(width: 600, height: 800);
    img.fill(photo, color: img.ColorRgb8(200, 150, 125));
    img.fillCircle(photo,
        x: 300, y: 400, radius: 100, color: img.ColorRgb8(150, 30, 30));
    final truth = PixelMask(600, 800);
    for (var y = 0; y < 800; y++) {
      for (var x = 0; x < 600; x++) {
        final dx = x - 300, dy = y - 400;
        truth.set(x, y, dx * dx + dy * dy <= 100 * 100);
      }
    }

    final sam = SamSegmenter();
    final watch = Stopwatch()..start();
    final encoded = await sam.encode(img.encodeJpg(photo), 600, 800);
    debugPrint('編碼 ${watch.elapsedMilliseconds} ms');
    watch.reset();
    final mask = await encoded.segment(const PixelRect(190, 290, 410, 510));
    debugPrint('解碼 ${watch.elapsedMilliseconds} ms');
    expect(mask.iou(truth), greaterThan(0.9));

    final refined = await encoded.segment(const PixelRect(190, 290, 410, 510),
        [(x: 300, y: 400, isWound: true)]);
    expect(refined.iou(truth), greaterThan(0.9));
    await encoded.dispose();
    await sam.dispose();
  });
}
