import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;
import '../imaging/imaging_params.dart';
import '../imaging/pixel_mask.dart';

/// 使用者的提示點，座標以照片像素為準。
typedef SamPoint = ({double x, double y, bool isWound});

/// 用 MobileSAM 依框框與提示點切出傷口。全部在手機上執行。
class SamSegmenter {
  static const _encoderAsset = 'assets/models/mobile_sam_encoder.onnx';
  static const _decoderAsset = 'assets/models/mobile_sam_decoder.onnx';

  /// 模型固定的輸入邊長與輸出邊長。
  static const inputSide = 1024;
  static const outputSide = 256;

  OrtSession? _encoder, _decoder;
  Future<void>? _loading;

  Future<void> _load() => _loading ??= () async {
        final runtime = OnnxRuntime();
        _encoder = await runtime.createSessionFromAsset(_encoderAsset);
        _decoder = await runtime.createSessionFromAsset(_decoderAsset);
      }();

  /// 照片編碼最花時間，每張只做一次；之後改提示點只需要重跑解碼。
  Future<SamImage> encode(Uint8List photo, int width, int height) async {
    await _load();
    final input = await Isolate.run(() => prepareInput(photo));
    final tensor =
        await OrtValue.fromList(input, [1, 3, inputSide, inputSide]);
    try {
      final out = await _encoder!.run({'image': tensor});
      return SamImage._(_decoder!, out['embedding']!, width, height);
    } finally {
      await tensor.dispose();
    }
  }

  Future<void> dispose() async {
    await _encoder?.close();
    await _decoder?.close();
  }

  /// 縮放到長邊 1024，靠左上放置，排成 CHW。
  static Float32List prepareInput(Uint8List photo) {
    final source = img.decodeImage(photo);
    if (source == null) throw const FormatException('照片無法讀取');
    final scale = inputSide / max(source.width, source.height);
    final resized = img.copyResize(
      source,
      width: (source.width * scale).round(),
      height: (source.height * scale).round(),
      interpolation: img.Interpolation.linear,
    );
    const plane = inputSide * inputSide;
    final out = Float32List(3 * plane);
    for (final p in resized) {
      final i = p.y * inputSide + p.x;
      out[i] = p.r.toDouble();
      out[plane + i] = p.g.toDouble();
      out[2 * plane + i] = p.b.toDouble();
    }
    return out;
  }

  /// 把 256×256 的分數圖放大回照片尺寸，大於 0 的是傷口。
  static PixelMask toMask(List<double> scores, int width, int height) {
    final mask = PixelMask(width, height);
    final step = outputSide / max(width, height);
    const last = outputSide - 1;
    for (var y = 0; y < height; y++) {
      final sy = ((y + 0.5) * step - 0.5).clamp(0.0, last.toDouble());
      final y0 = sy.floor(), y1 = min(y0 + 1, last);
      final fy = sy - y0;
      for (var x = 0; x < width; x++) {
        final sx = ((x + 0.5) * step - 0.5).clamp(0.0, last.toDouble());
        final x0 = sx.floor(), x1 = min(x0 + 1, last);
        final fx = sx - x0;
        final top = scores[y0 * outputSide + x0] * (1 - fx) +
            scores[y0 * outputSide + x1] * fx;
        final bottom = scores[y1 * outputSide + x0] * (1 - fx) +
            scores[y1 * outputSide + x1] * fx;
        if (top * (1 - fy) + bottom * fy > 0) mask.set(x, y, true);
      }
    }
    return mask;
  }
}

/// 編碼完成的照片，可以反覆用不同的提示切割。用完要 [dispose]。
class SamImage {
  final OrtSession _decoder;
  final OrtValue _embedding;
  final int width, height;
  SamImage._(this._decoder, this._embedding, this.width, this.height);

  Future<PixelMask> segment(PixelRect box,
      [List<SamPoint> points = const []]) async {
    final scale = SamSegmenter.inputSide / max(width, height);
    final coordinates = [
      for (final v in [
        box.left, box.top, box.right, box.bottom,
        for (final p in points) ...[p.x, p.y],
      ])
        v * scale,
    ];
    // 標籤 2、3 是框的左上與右下，1 是傷口，0 不是傷口。
    final labels = <double>[2, 3, for (final p in points) p.isWound ? 1 : 0];
    final inputs = {
      'points': await OrtValue.fromList(
          Float32List.fromList(coordinates), [1, labels.length, 2]),
      'labels':
          await OrtValue.fromList(Float32List.fromList(labels), [1, labels.length]),
    };
    Map<String, OrtValue>? out;
    try {
      out = await _decoder.run({'embedding': _embedding, ...inputs});
      final scores = (await out['mask']!.asFlattenedList())
          .map((v) => (v as num).toDouble())
          .toList();
      return SamSegmenter.toMask(scores, width, height)
          .fillHoles()
          .keepLargeParts(ImagingParams.minPartRatio);
    } finally {
      for (final v in [...inputs.values, ...?out?.values]) {
        await v.dispose();
      }
    }
  }

  Future<void> dispose() => _embedding.dispose();
}
