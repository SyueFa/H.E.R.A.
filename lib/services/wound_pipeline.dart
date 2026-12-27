import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import '../imaging/jpeg_metadata.dart';
import '../imaging/area_estimation.dart';
import '../imaging/color_math.dart';
import '../imaging/pixel_mask.dart';
import '../imaging/skin_reference.dart';
import '../imaging/tissue_analysis.dart';
import '../imaging/torch_capture.dart';
import '../imaging/wound_segmentation.dart';
import '../models/camera_settings.dart';
import 'capture_service.dart';

/// 處理完的連拍，加上可以顯示的照片。
class ProcessedCapture {
  final CaptureResult result;

  /// 跟分析影像同尺寸的補光照片（JPEG），遮罩座標可以直接對應。
  final Uint8List photo;
  final CameraGeometry? geometry;
  final bool raw;
  final String colorId;
  final CameraSettings? settings;
  final bool reusedSettings;

  const ProcessedCapture(
    this.result,
    this.photo, {
    this.geometry,
    this.raw = false,
    this.colorId = CaptureShots.jpegColor,
    this.settings,
    this.reusedSettings = false,
  });

  /// 拍攝條件，跟紀錄一起保存，之後用來檢查準確度。
  Map<String, Object?> get record => {
        'raw': raw,
        'color_id': colorId,
        'torch_ratio': result.torchRatio,
        'flat_field': result.flatFieldApplied,
        'settings': settings?.values,
        'reused_settings': reusedSettings,
        if (geometry case final g?) ...{
          'distance_cm': g.distanceCm,
          'distance_calibrated': g.distanceCalibrated,
          'focal_length_mm': g.focalLengthMm,
          'sensor_long_side_mm': g.sensorLongSideMm,
        },
        'width': width,
        'height': height,
      };

  int get width => result.torchOnly.width;
  int get height => result.torchOnly.height;
}

/// 自動找邊界的結果。找不到傷口時 [mask] 是 null。
typedef SegmentResult = ({PixelMask? mask, bool skinChanged});

/// 最後的量測結果。
typedef WoundMeasurement = ({
  AreaEstimate area,
  Map<TissueClass, double> tissue,
  bool skinChanged,
});

/// 影像運算都在另一個 isolate 執行，畫面才不會卡住。
class WoundPipeline {
  const WoundPipeline();

  Future<ProcessedCapture> process(CaptureShots shots, Float32List? flatField) {
    return Isolate.run(() {
      img.Image? jpeg;
      CaptureFrame load(String path) {
        if (shots.raw) return CaptureFrame.fromRaw(File(path).readAsBytesSync());
        final image = toWorkingSize(_decode(path));
        // 第一張補光照片同時用來顯示。
        if (path == shots.torch.first) jpeg = image;
        return CaptureFrame.fromSrgb(image);
      }

      final torch = shots.torch.map(load).toList();
      final before = shots.ambientBefore.map(load).toList();
      final after = shots.ambientAfter.map(load).toList();
      if (shots.raw) exposeRaw(torch, [...before, ...after]);
      return ProcessedCapture(
        processCapture(
          torch: torch,
          ambientBefore: before,
          ambientAfter: after,
          flatField: flatField,
        ),
        // 照片會被分享出去，不保留拍攝時間等資料。
        stripJpegMetadata(img.encodeJpg(
            jpeg ?? torch.first.image.toSrgbImage(), quality: 90)),
        geometry: shots.geometry,
        raw: shots.raw,
        colorId: shots.colorId,
        settings: shots.settings,
        reusedSettings: shots.reusedSettings,
      );
    });
  }

  Future<Float32List> flatField(ProcessedCapture capture) =>
      Isolate.run(() => buildFlatField(capture.result.torchOnly));

  Future<Rgb> baselineSkin(ProcessedCapture capture, {required bool force}) =>
      Isolate.run(
        () => measureBaselineSkin(
          capture.result,
          skinFrame(capture.width, capture.height),
          force: force,
        ),
      );

  /// 自動找傷口邊界。
  Future<SegmentResult> segment(
    ProcessedCapture capture,
    PixelRect box,
    Rgb baselineSkin,
  ) =>
      Isolate.run(() {
        final wound = _normalize(capture.result, box, baselineSkin);
        PixelMask? mask;
        try {
          mask = segmentByDeltaE(wound).mask;
        } on RetakeException catch (e) {
          if (e.reason != RetakeReason.noWound) rethrow;
        }
        return (mask: mask, skinChanged: wound.skinChanged);
      });

  /// 用使用者確認過的範圍計算顏色比例與面積。
  Future<WoundMeasurement> measure(
    ProcessedCapture capture,
    PixelRect box,
    Rgb baselineSkin,
    PixelMask mask,
  ) =>
      Isolate.run(() {
        final wound =
            _normalize(capture.result, box, baselineSkin, knownWound: mask);
        return (
          area: estimateArea(
            maskPixels: mask.count,
            imageLongSide: max(mask.width, mask.height),
            geometry: capture.geometry,
          ),
          tissue: analyzeTissue(wound, mask),
          skinChanged: wound.skinChanged,
        );
      });

  /// 健康皮膚對準框：畫面正中央，邊長是短邊的 [skinFrameRatio]。
  static const skinFrameRatio = 0.35;
  static PixelRect skinFrame(int width, int height) {
    final side = (min(width, height) * skinFrameRatio).round();
    final left = (width - side) ~/ 2, top = (height - side) ~/ 2;
    return PixelRect(left, top, left + side, top + side);
  }

  static NormalizedWound _normalize(
    CaptureResult capture,
    PixelRect box,
    Rgb baselineSkin, {
    PixelMask? knownWound,
  }) {
    final wound =
        normalizeBySkin(capture, box, baselineSkin, knownWound: knownWound);
    if (!wound.skinChanged) return wound;
    // 周圍膚色變化大時，照周圍校色會把紅腫抵消掉，改成只校正亮度。
    return normalizeBySkin(capture, box, baselineSkin,
        knownWound: knownWound, useBaselineColor: true);
  }

  static img.Image _decode(String path) {
    final decoded = img.decodeImage(File(path).readAsBytesSync());
    if (decoded == null) throw const FormatException('照片無法讀取');
    return decoded;
  }
}

/// 遮罩存成黑白 PNG。
Uint8List encodeMask(PixelMask mask) {
  final out = img.Image(width: mask.width, height: mask.height, numChannels: 1);
  var i = 0;
  for (final p in out) {
    p.r = mask.data[i++] * 255;
  }
  return img.encodePng(out);
}

PixelMask? decodeMask(Uint8List bytes) {
  final image = img.decodePng(bytes);
  if (image == null) return null;
  final mask = PixelMask(image.width, image.height);
  var i = 0;
  for (final p in image) {
    mask.data[i++] = p.r > 127 ? 1 : 0;
  }
  return mask;
}
