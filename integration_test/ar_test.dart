import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/services/capture_service.dart';
import 'package:hera/services/depth_scanner.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';

/// 在裝了 ARCore 的 Android 模擬器或實機上執行，要先授予相機權限。
///
/// 模擬器的鏡頭不會動，不一定有深度；這裡主要檢查開啟、畫面更新、
/// 拍攝與重新開啟都不會壞掉。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AR 掃描能開啟、更新狀態、重新開啟', (tester) async {
    expect(await DepthScanner.isSupported(), true);
    for (var round = 0; round < 2; round++) {
      final scanner = DepthScanner();
      var updates = 0;
      scanner.state.addListener(() => updates++);
      final preview = await scanner.open();
      await tester.pumpWidget(Center(
          child: AspectRatio(
              aspectRatio: preview.aspect,
              child: Texture(textureId: preview.textureId))));
      for (var i = 0; i < 40 && scanner.state.value.points < 20; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      debugPrint('AR 狀態 ${scanner.state.value}，更新 $updates 次');
      expect(scanner.failure.value, isNull);
      try {
        final photo = await scanner.snap();
        final image = img.decodeJpg(photo.photo)!;
        expect((image.width, image.height), (photo.width, photo.height));
        debugPrint('AR 深度點 ${photo.points.length ~/ 3}');
      } on CaptureException catch (e) {
        debugPrint('AR 沒有深度：${e.message}');
        expect(e.message, contains('還沒量到深度'));
      }
      await scanner.close();
    }
  });
}
