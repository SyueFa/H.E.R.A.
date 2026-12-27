import 'dart:typed_data';

/// 像素範圍，右邊與下邊不含。
class PixelRect {
  final int left, top, right, bottom;
  const PixelRect(this.left, this.top, this.right, this.bottom);

  int get width => right - left;
  int get height => bottom - top;
  bool get isEmpty => width <= 0 || height <= 0;

  bool contains(int x, int y) =>
      x >= left && x < right && y >= top && y < bottom;

  /// 各邊往外擴 [ratio] 倍的寬高，並限制在影像範圍內。
  PixelRect expand(double ratio, int imageWidth, int imageHeight) {
    final dx = (width * ratio).round(), dy = (height * ratio).round();
    return PixelRect(left - dx, top - dy, right + dx, bottom + dy)
        .clampTo(imageWidth, imageHeight);
  }

  PixelRect clampTo(int w, int h) => PixelRect(
        left.clamp(0, w),
        top.clamp(0, h),
        right.clamp(0, w),
        bottom.clamp(0, h),
      );
}

/// 二值遮罩，1 代表選取。
class PixelMask {
  final int width, height;
  final Uint8List data;

  PixelMask(this.width, this.height, [Uint8List? data])
      : data = data ?? Uint8List(width * height) {
    if (this.data.length != width * height) {
      throw ArgumentError('遮罩資料長度與尺寸不符');
    }
  }

  PixelMask copy() => PixelMask(width, height, Uint8List.fromList(data));

  bool at(int x, int y) => data[y * width + x] != 0;
  void set(int x, int y, bool on) => data[y * width + x] = on ? 1 : 0;

  int get count {
    var n = 0;
    for (final v in data) {
      n += v;
    }
    return n;
  }

  void _checkSameSize(PixelMask o) {
    if (o.width != width || o.height != height) {
      throw ArgumentError('兩個遮罩的尺寸不同');
    }
  }

  /// 交集 ÷ 聯集。兩個都是空的視為完全相同。
  double iou(PixelMask other) {
    _checkSameSize(other);
    var inter = 0, union = 0;
    for (var i = 0; i < data.length; i++) {
      inter += data[i] & other.data[i];
      union += data[i] | other.data[i];
    }
    return union == 0 ? 1 : inter / union;
  }

  PixelMask union(PixelMask other) {
    _checkSameSize(other);
    final out = copy();
    for (var i = 0; i < data.length; i++) {
      out.data[i] |= other.data[i];
    }
    return out;
  }

  /// 以邊長 2r+1 的方形侵蝕。影像外視為未選取。
  PixelMask erode(int r) => _morph(r, (sum, full) => sum == full);

  /// 以邊長 2r+1 的方形膨脹。
  PixelMask dilate(int r) => _morph(r, (sum, full) => sum > 0);

  PixelMask open(int r) => erode(r).dilate(r);
  PixelMask close(int r) => dilate(r).erode(r);

  PixelMask _morph(int r, bool Function(int sum, int full) keep) {
    if (r <= 0) return copy();
    final full = 2 * r + 1;
    Uint8List pass(Uint8List src, int lines, int len, int lineStep, int step) {
      final out = Uint8List(src.length);
      for (var l = 0; l < lines; l++) {
        final base = l * lineStep;
        var sum = 0;
        for (var i = 0; i < r && i < len; i++) {
          sum += src[base + i * step];
        }
        for (var i = 0; i < len; i++) {
          if (i + r < len) sum += src[base + (i + r) * step];
          if (i - r - 1 >= 0) sum -= src[base + (i - r - 1) * step];
          if (keep(sum, full)) out[base + i * step] = 1;
        }
      }
      return out;
    }

    final horizontal = pass(data, height, width, width, 1);
    return PixelMask(width, height, pass(horizontal, width, height, 1, width));
  }

  /// 把被選取區域完全包圍的洞填滿。
  PixelMask fillHoles() {
    final outside = Uint8List(data.length);
    final stack = <int>[];
    void push(int i) {
      if (data[i] == 0 && outside[i] == 0) {
        outside[i] = 1;
        stack.add(i);
      }
    }

    for (var x = 0; x < width; x++) {
      push(x);
      push((height - 1) * width + x);
    }
    for (var y = 0; y < height; y++) {
      push(y * width);
      push(y * width + width - 1);
    }
    _flood(stack, push);
    final out = PixelMask(width, height);
    for (var i = 0; i < data.length; i++) {
      out.data[i] = 1 - outside[i];
    }
    return out;
  }

  /// 去掉零碎的區塊，只留下面積達到最大區塊 [ratio] 倍的（上下左右相鄰
  /// 算同一塊）。傷口可能分成好幾塊，不能只留最大的。
  PixelMask keepLargeParts(double ratio) {
    final parts = _parts();
    final largest = parts.fold(0, (n, p) => p.length > n ? p.length : n);
    return _from(parts.where((p) => p.length >= largest * ratio));
  }

  /// 只留下有 [share] 以上落在 [box] 中央的區塊，中央是長寬各 [ratio] 倍的
  /// 範圍。都不符合時不做篩選，讓使用者自己決定。
  PixelMask keepCentralParts(PixelRect box, double ratio, double share) {
    final dx = (box.width * (1 - ratio) / 2).round();
    final dy = (box.height * (1 - ratio) / 2).round();
    final center = PixelRect(
        box.left + dx, box.top + dy, box.right - dx, box.bottom - dy);
    final kept = _parts().where((part) =>
        part.where((i) => center.contains(i % width, i ~/ width)).length >=
        part.length * share).toList();
    return kept.isEmpty ? copy() : _from(kept);
  }

  /// 從 ([x], [y]) 開始，相連且被選取的那一塊。該點沒有選取時是空的。
  PixelMask partAt(int x, int y) {
    final start = y * width + x;
    return _from(data[start] == 0
        ? const []
        : [_region(start, Uint8List(data.length))]);
  }

  List<List<int>> _parts() {
    final seen = Uint8List(data.length);
    return [
      for (var i = 0; i < data.length; i++)
        if (data[i] != 0 && seen[i] == 0) _region(i, seen),
    ];
  }

  List<int> _region(int start, Uint8List seen) {
    final region = <int>[start];
    seen[start] = 1;
    final stack = <int>[start];
    _flood(stack, (i) {
      if (data[i] != 0 && seen[i] == 0) {
        seen[i] = 1;
        stack.add(i);
        region.add(i);
      }
    });
    return region;
  }

  PixelMask _from(Iterable<List<int>> parts) {
    final out = PixelMask(width, height);
    for (final part in parts) {
      for (final i in part) {
        out.data[i] = 1;
      }
    }
    return out;
  }

  void _flood(List<int> stack, void Function(int) visit) {
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      final x = i % width;
      if (x > 0) visit(i - 1);
      if (x < width - 1) visit(i + 1);
      if (i >= width) visit(i - width);
      if (i < data.length - width) visit(i + width);
    }
  }
}
