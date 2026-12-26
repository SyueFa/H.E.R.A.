import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../imaging/area_estimation.dart';
import '../models/camera_settings.dart';
import 'android_capture_service.dart';

/// 一次連拍的照片路徑，都在暫存目錄。
class CaptureShots {
  final List<String> torch;
  final List<String> ambientBefore;
  final List<String> ambientAfter;

  /// 是 RAW 顯影的線性影像，不是 JPEG。
  final bool raw;

  /// 顏色處理方式的代號。代號不同的照片，顏色不能直接比較。
  final String colorId;
  static const jpegColor = 'jpeg';

  /// 換算實際面積用的鏡頭資料。手機沒有提供時是 null。
  final CameraGeometry? geometry;

  /// 這次使用的曝光與白平衡，以及是不是沿用建檔時的設定。
  final CameraSettings? settings;
  final bool reusedSettings;

  const CaptureShots({
    required this.torch,
    required this.ambientBefore,
    required this.ambientAfter,
    this.raw = false,
    this.colorId = jpegColor,
    this.geometry,
    this.settings,
    this.reusedSettings = false,
  });

  List<String> get all => [...ambientBefore, ...torch, ...ambientAfter];
}

class CaptureException implements Exception {
  final String message;
  final bool permissionDenied;
  const CaptureException(this.message, {this.permissionDenied = false});
  @override
  String toString() => message;
}

/// 控制相機完成「無補光 → 補光 → 無補光」連拍。
abstract interface class CaptureService {
  /// [advanced] 只有 Android 支援，其他平台一律用 camera 套件。
  factory CaptureService({required bool advanced}) =>
      advanced && defaultTargetPlatform == TargetPlatform.android
          ? AndroidCaptureService()
          : PluginCaptureService();

  /// 失敗時丟出 [CaptureException]。
  Future<void> open();
  Widget preview({Widget? overlay});

  /// 目前的拍攝距離。無法得知時是 null。
  ValueListenable<double?> get distanceCm;

  /// [resetColor] 重新取得這支手機的 RAW 顏色係數，只在補光校正時使用。
  /// [settings] 是建檔時的曝光與白平衡，手機支援時會沿用。
  Future<CaptureShots> capture(
      {bool resetColor = false, CameraSettings? settings});
  Future<void> close();
}

/// 使用 camera 套件，拿到的是手機處理過的 JPEG，也不能鎖定白平衡，
/// 所以顏色只能近似，也無法得知距離。
class PluginCaptureService implements CaptureService {
  static const _settle = Duration(milliseconds: 900);
  static const _torchSwitch = Duration(milliseconds: 250);

  CameraController? _controller;

  @override
  final ValueListenable<double?> distanceCm = ValueNotifier(null);

  @override
  Widget preview({Widget? overlay}) =>
      CameraPreview(_controller!, child: overlay);

  @override
  Future<void> open() async {
    try {
      await _open();
    } on CameraException catch (e) {
      throw CaptureException(
        e.description ?? e.code,
        permissionDenied: e.code.startsWith('CameraAccess'),
      );
    }
  }

  Future<void> _open() async {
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

  @override
  Future<void> close() async {
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }

  @override
  Future<CaptureShots> capture(
      {bool resetColor = false, CameraSettings? settings}) async {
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
