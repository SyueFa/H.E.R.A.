import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

/// 一次連拍的照片路徑，都在暫存目錄。
class CaptureShots {
  final List<String> torch;
  final List<String> ambientBefore;
  final List<String> ambientAfter;

  const CaptureShots({
    required this.torch,
    required this.ambientBefore,
    required this.ambientAfter,
  });

  List<String> get all => [...ambientBefore, ...torch, ...ambientAfter];
}

/// 控制相機完成「無補光 → 補光 → 無補光」連拍。
///
/// 使用 camera 套件，拿到的是手機處理過的 JPEG，也不能鎖定白平衡，
/// 所以顏色只能近似。
class CaptureService {
  static const _settle = Duration(milliseconds: 900);
  static const _torchSwitch = Duration(milliseconds: 250);

  CameraController? _controller;
  CameraController? get controller => _controller;

  Future<void> open() async {
    final cameras = await availableCameras();
    final back = cameras
        .where((c) => c.lensDirection == CameraLensDirection.back)
        .firstOrNull;
    if (back == null) {
      throw CameraException('noBackCamera', '這支裝置沒有後鏡頭');
    }
    final controller = CameraController(
      back,
      ResolutionPreset.veryHigh,
      enableAudio: false,
    );
    try {
      await controller.initialize();
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
      _controller = controller;
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
  }

  Future<void> close() async {
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }

  Future<CaptureShots> capture() async {
    final camera = _controller;
    if (camera == null) throw StateError('相機還沒開啟');
    Future<String> shoot() async => (await camera.takePicture()).path;

    try {
      // 先開燈測光再鎖定，補光時才不會過曝；關燈後沿用同一組曝光，
      // 兩種照片相減才有意義。
      await camera.setFlashMode(FlashMode.torch);
      await Future<void>.delayed(_settle);
      await camera.setFocusMode(FocusMode.locked);
      await camera.setExposureMode(ExposureMode.locked);

      await camera.setFlashMode(FlashMode.off);
      await Future<void>.delayed(_torchSwitch);
      final before = [await shoot(), await shoot()];

      await camera.setFlashMode(FlashMode.torch);
      await Future<void>.delayed(_torchSwitch);
      final torch = [await shoot(), await shoot(), await shoot()];

      await camera.setFlashMode(FlashMode.off);
      await Future<void>.delayed(_torchSwitch);
      final after = [await shoot()];
      return CaptureShots(
          torch: torch, ambientBefore: before, ambientAfter: after);
    } finally {
      await _restore(camera);
    }
  }

  /// 還原相機狀態。失敗不能蓋掉真正的拍攝錯誤。
  Future<void> _restore(CameraController camera) async {
    for (final reset in [
      () => camera.setFlashMode(FlashMode.off),
      () => camera.setExposureMode(ExposureMode.auto),
      () => camera.setFocusMode(FocusMode.auto),
    ]) {
      try {
        await reset();
      } on CameraException catch (_) {}
    }
  }
}
