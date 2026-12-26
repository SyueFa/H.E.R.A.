import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;
import '../imaging/pixel_mask.dart';

/// 用 YOLO 格式的 ONNX 模型找傷口位置。模型檔不存在時回傳空清單，
/// 由使用者自己畫框。
class WoundDetector {
  static const modelPath = 'assets/models/wound_detector.onnx';
  static const minConfidence = 0.35;

  /// 兩個框重疊超過這個比例就視為同一個傷口。
  static const maxOverlap = 0.5;

  /// 模型固定的輸入邊長，訓練與匯出時要一致。
  static const inputSide = 640;

  OrtSession? _session;
  Future<bool>? _loading;

  WoundDetector();

  /// 測試用：直接使用已經開好的模型。
  WoundDetector.withSession(this._session) : _loading = Future.value(true);

  Future<bool> get isAvailable => _loading ??= _load();

  Future<bool> _load() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    if (!manifest.listAssets().contains(modelPath)) return false;
    _session = await OnnxRuntime().createSessionFromAsset(modelPath);
    return true;
  }

  /// 由可信度高到低排列。
  Future<List<PixelRect>> detect(Uint8List jpeg, int width, int height) async {
    if (!await isAvailable) return const [];
    final session = _session!;
    final input = await Isolate.run(() => prepareInput(jpeg));
    final tensor =
        await OrtValue.fromList(input, [1, 3, inputSide, inputSide]);
    Map<String, OrtValue>? out;
    try {
      out = await session.run({session.inputNames.first: tensor});
      final result = out[session.outputNames.first]!;
      final values = [
        for (final v in await result.asFlattenedList()) (v as num).toDouble(),
      ];
      return parseBoxes(values, result.shape, width, height);
    } finally {
      for (final v in [tensor, ...?out?.values]) {
        await v.dispose();
      }
    }
  }

  static ({double scale, int left, int top}) _fit(int width, int height) {
    final scale = inputSide / max(width, height);
    return (
      scale: scale,
      left: (inputSide - (width * scale).round()) ~/ 2,
      top: (inputSide - (height * scale).round()) ~/ 2,
    );
  }

  /// 等比例縮放後置中，空白補灰色，數值換成 0～1，排成 CHW。
  /// 跟訓練時的前處理一致。
  static Float32List prepareInput(Uint8List photo) {
    final source = img.decodeImage(photo);
    if (source == null) throw const FormatException('照片無法讀取');
    final fit = _fit(source.width, source.height);
    final resized = img.copyResize(
      source,
      width: (source.width * fit.scale).round(),
      height: (source.height * fit.scale).round(),
      interpolation: img.Interpolation.linear,
    );
    const plane = inputSide * inputSide;
    final out = Float32List(3 * plane)..fillRange(0, 3 * plane, 114 / 255);
    for (final p in resized) {
      final i = (p.y + fit.top) * inputSide + p.x + fit.left;
      out[i] = p.r / 255;
      out[plane + i] = p.g / 255;
      out[2 * plane + i] = p.b / 255;
    }
    return out;
  }

  /// 解讀 [1, 4 + 類別數, 候選框數] 的輸出：中心 x、y、寬、高，接著是各類別分數。
  static List<PixelRect> parseBoxes(
      List<double> values, List<int> shape, int width, int height) {
    if (shape.length != 3 || shape[0] != 1 || shape[1] < 5 ||
        values.length != shape[1] * shape[2]) {
      throw FormatException('定位模型的輸出格式不對：$shape');
    }
    final rows = shape[1], count = shape[2];
    final fit = _fit(width, height);
    final found = <({PixelRect box, double score})>[];
    for (var i = 0; i < count; i++) {
      var score = 0.0;
      for (var c = 4; c < rows; c++) {
        score = max(score, values[c * count + i]);
      }
      if (score < minConfidence) continue;
      final x = values[i] - fit.left, y = values[count + i] - fit.top;
      final w = values[2 * count + i], h = values[3 * count + i];
      final box = PixelRect(
        ((x - w / 2) / fit.scale).floor(),
        ((y - h / 2) / fit.scale).floor(),
        ((x + w / 2) / fit.scale).ceil(),
        ((y + h / 2) / fit.scale).ceil(),
      ).clampTo(width, height);
      if (!box.isEmpty) found.add((box: box, score: score));
    }
    found.sort((a, b) => b.score.compareTo(a.score));
    final kept = <PixelRect>[];
    for (final f in found) {
      if (kept.every((k) => _iou(k, f.box) <= maxOverlap)) kept.add(f.box);
    }
    return kept;
  }

  static double _iou(PixelRect a, PixelRect b) {
    final w = min(a.right, b.right) - max(a.left, b.left);
    final h = min(a.bottom, b.bottom) - max(a.top, b.top);
    if (w <= 0 || h <= 0) return 0;
    final both = w * h;
    return both / (a.width * a.height + b.width * b.height - both);
  }

  Future<void> dispose() async => _session?.close();
}
