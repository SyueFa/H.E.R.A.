import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';
import '../imaging/pixel_mask.dart';

/// 用 YOLOv8n 找傷口位置。模型檔不存在時回傳空清單，由使用者自己畫框。
class WoundDetector {
  static const modelPath = 'assets/models/wound_det_int8.tflite';
  static const minConfidence = 0.35;

  YOLO? _model;
  Future<bool>? _loading;

  Future<bool> get isAvailable => _loading ??= _load();

  Future<bool> _load() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    if (!manifest.listAssets().contains(modelPath)) return false;
    final model = YOLO(modelPath: modelPath, task: YOLOTask.detect);
    if (!await model.loadModel()) return false;
    _model = model;
    return true;
  }

  Future<List<PixelRect>> detect(Uint8List jpeg, int width, int height) async {
    if (!await isAvailable) return const [];
    final result =
        await _model!.predict(jpeg, confidenceThreshold: minConfidence);
    return parseBoxes(result, width, height);
  }

  static List<PixelRect> parseBoxes(
      Map<String, dynamic> result, int width, int height) {
    double? number(Map box, String key) => (box[key] as num?)?.toDouble();
    final out = <PixelRect>[];
    for (final box in (result['boxes'] as List? ?? const []).whereType<Map>()) {
      final x1 = number(box, 'x1_norm'), y1 = number(box, 'y1_norm');
      final x2 = number(box, 'x2_norm'), y2 = number(box, 'y2_norm');
      if (x1 == null || y1 == null || x2 == null || y2 == null) continue;
      final rect = PixelRect(
        (x1 * width).floor(),
        (y1 * height).floor(),
        (x2 * width).ceil(),
        (y2 * height).ceil(),
      ).clampTo(width, height);
      if (!rect.isEmpty) out.add(rect);
    }
    return out;
  }

  void dispose() => _model?.dispose();
}
