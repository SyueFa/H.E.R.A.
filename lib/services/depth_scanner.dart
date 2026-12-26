import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../imaging/depth_area.dart';
import 'capture_service.dart';

typedef DepthState = ({bool tracking, int points, double? distanceCm});

/// 用 ARCore 掃描深度。只有 Android 支援。
class DepthScanner {
  static const _channel = MethodChannel('hera/depth');

  final state = ValueNotifier<DepthState>(
      (tracking: false, points: 0, distanceCm: null));

  /// 掃描中斷的原因。
  final failure = ValueNotifier<String?>(null);

  static Future<bool> isSupported() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('supported') ?? false;
    } on PlatformException catch (_) {
      return false;
    }
  }

  Future<({int textureId, double aspect})> open() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'state') {
        final r = call.arguments as Map;
        state.value = (
          tracking: r['tracking'] == true,
          points: r['points'] as int,
          distanceCm: (r['distanceCm'] as num?)?.toDouble(),
        );
      } else if (call.method == 'failed') {
        failure.value = call.arguments as String;
      }
    });
    final r = await _call('open');
    return (
      textureId: r['textureId']! as int,
      aspect: (r['width']! as int) / (r['height']! as int),
    );
  }

  Future<DepthPhoto> snap() async {
    final r = await _call('snap');
    double number(String key) => (r[key]! as num).toDouble();
    final photo = DepthPhoto(
      photo: r['photo']! as Uint8List,
      width: r['side']! as int,
      height: r['side']! as int,
      points: r['points']! as Float32List,
      fx: number('fx'), fy: number('fy'), cx: number('cx'), cy: number('cy'),
    );
    return compute((args) => args.$1.rotated(args.$2),
        (photo, r['rotation']! as int));
  }

  Future<void> close() => _channel.invokeMethod<void>('close');

  Future<Map<String, Object?>> _call(String method) async {
    try {
      return (await _channel.invokeMapMethod<String, Object?>(method))!;
    } on PlatformException catch (e) {
      throw CaptureException(e.message ?? e.code,
          permissionDenied: e.code == 'permission');
    }
  }
}
