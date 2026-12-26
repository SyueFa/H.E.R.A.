import 'dart:math';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'color_math.dart';

/// 線性 RGB 影像，每個像素連續存放 R、G、B。
class LinearImage {
  final int width, height;
  final Float32List data;

  LinearImage(this.width, this.height, [Float32List? data])
      : data = data ?? Float32List(width * height * 3);

  /// 相機輸出的 JPEG 只能用反伽瑪近似成線性，手機內部的色調處理無法還原。
  factory LinearImage.fromSrgb(img.Image source) {
    final out = LinearImage(source.width, source.height);
    var i = 0;
    for (final p in source) {
      out.data[i++] = srgbLut[p.r.toInt()];
      out.data[i++] = srgbLut[p.g.toInt()];
      out.data[i++] = srgbLut[p.b.toInt()];
    }
    return out;
  }

  int get pixelCount => width * height;

  Rgb at(int x, int y) {
    final i = (y * width + x) * 3;
    return (r: data[i], g: data[i + 1], b: data[i + 2]);
  }

  double luminanceAt(int pixel) {
    final i = pixel * 3;
    return luminance(data[i], data[i + 1], data[i + 2]);
  }

  Float32List toLuminance() {
    final out = Float32List(pixelCount);
    for (var i = 0; i < out.length; i++) {
      out[i] = luminanceAt(i);
    }
    return out;
  }

  double get meanLuminance {
    var sum = 0.0;
    for (var i = 0; i < pixelCount; i++) {
      sum += luminanceAt(i);
    }
    return sum / pixelCount;
  }

  /// 轉回可以顯示的 sRGB 影像。[gain] 用來提亮偏暗的純補光圖。
  img.Image toSrgbImage({double gain = 1}) {
    final out = img.Image(width: width, height: height);
    var i = 0;
    for (final p in out) {
      p.r = (linearToSrgb(data[i++] * gain) * 255).round();
      p.g = (linearToSrgb(data[i++] * gain) * 255).round();
      p.b = (linearToSrgb(data[i++] * gain) * 255).round();
    }
    return out;
  }
}

/// 邊長 2r+1 的方形平均，邊界只平均影像內的像素。
Float32List boxBlur(Float32List src, int width, int height, int r) {
  Float32List pass(Float32List s, int lines, int len, int lineStep, int step) {
    final out = Float32List(s.length);
    for (var l = 0; l < lines; l++) {
      final base = l * lineStep;
      var sum = 0.0;
      for (var i = 0; i < min(r, len); i++) {
        sum += s[base + i * step];
      }
      for (var i = 0; i < len; i++) {
        if (i + r < len) sum += s[base + (i + r) * step];
        if (i - r - 1 >= 0) sum -= s[base + (i - r - 1) * step];
        out[base + i * step] =
            sum / (min(i + r, len - 1) - max(i - r, 0) + 1);
      }
    }
    return out;
  }

  final h = pass(src, height, width, width, 1);
  return pass(h, width, height, 1, width);
}
