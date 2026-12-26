import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../imaging/area_estimation.dart';
import '../models/camera_settings.dart';
import 'capture_service.dart';

/// 手機相機支援的功能，讓使用者與開發者知道量測能做到什麼程度。
class CameraCapabilities {
  final Map<String, Object?> _values;
  const CameraCapabilities(this._values);

  static const _labels = {
    'torch': '補光燈',
    'exposureLock': '鎖定曝光',
    'whiteBalanceLock': '鎖定白平衡',
    'srgbCurve': '標準色調曲線',
    'manualSensor': '手動曝光',
    'raw': 'RAW 照片',
  };

  /// 功能名稱與是否支援。
  Map<String, bool> get features =>
      _labels.map((key, label) => MapEntry(label, _values[key] == true));

  String get phone => _values['phone'] as String? ?? 'android';

  /// 能拍 RAW 並固定曝光，才建議使用進階相機。
  bool get supportsFullMode =>
      ['torch', 'exposureLock', 'whiteBalanceLock', 'manualSensor', 'raw']
          .every((key) => _values[key] == true);

  String get distance => switch (_values['distance']) {
        'calibrated' => '已校正',
        'approximate' => '約略值，可能有誤差',
        _ => '不支援，面積只能比較像素',
      };

  static Future<CameraCapabilities> load() async => CameraCapabilities(
        await AndroidCaptureService.channel
                .invokeMapMethod<String, Object?>('capabilities') ??
            const {},
      );
}

/// 直接控制 Camera2：能鎖定白平衡，也能取得對焦距離換算面積。
class AndroidCaptureService implements CaptureService {
  static const channel = MethodChannel('hera/camera');

  /// 手機支援時拍 RAW，不支援會自動改拍 JPEG。
  final bool raw;
  AndroidCaptureService({this.raw = true});

  final _distance = ValueNotifier<double?>(null);
  ({int id, double aspect})? _texture;

  @override
  ValueListenable<double?> get distanceCm => _distance;

  @override
  Future<void> open() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'distance') {
        _distance.value = (call.arguments as num?)?.toDouble();
      }
    });
    final r = await _guard(
        () => channel.invokeMapMethod<String, Object?>('open', {'raw': raw}));
    _texture = (
      id: r!['textureId']! as int,
      aspect: (r['width']! as int) / (r['height']! as int),
    );
  }

  @override
  Widget preview({Widget? overlay}) {
    final texture = _texture!;
    return AspectRatio(
      aspectRatio: texture.aspect,
      child: Stack(
        fit: StackFit.expand,
        children: [Texture(textureId: texture.id), ?overlay],
      ),
    );
  }

  @override
  Future<CaptureShots> capture(
          {bool resetColor = false, CameraSettings? settings}) async =>
      parseShots((await _guard(() => channel.invokeMapMethod<String, Object?>(
          'capture',
          {'resetColor': resetColor, 'settings': settings?.values})))!);

  @override
  Future<void> close() async {
    _texture = null;
    await channel.invokeMethod<void>('close');
  }

  static CaptureShots parseShots(Map<String, Object?> r) {
    List<String> paths(String key) => (r[key]! as List).cast<String>();
    final distance = (r['distanceCm'] as num?)?.toDouble();
    final focal = (r['focalLengthMm'] as num?)?.toDouble();
    final sensor = (r['sensorLongSideMm'] as num?)?.toDouble();
    return CaptureShots(
      torch: paths('torch'),
      ambientBefore: paths('ambientBefore'),
      ambientAfter: paths('ambientAfter'),
      raw: r['raw'] == true,
      colorId: r['colorId'] as String? ?? CaptureShots.jpegColor,
      settings: CameraSettings.from(r['settings']),
      reusedSettings: r['reusedSettings'] == true,
      geometry: distance == null || focal == null || sensor == null
          ? null
          : CameraGeometry(
              focalLengthMm: focal,
              sensorLongSideMm: sensor,
              distanceCm: distance,
              distanceCalibrated: r['distanceCalibrated'] == true,
            ),
    );
  }

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      throw CaptureException(e.message ?? e.code,
          permissionDenied: e.code == 'permission');
    }
  }
}
