import 'dart:typed_data';

/// 移除 JPEG 裡的拍攝時間、機型、位置等附加資料，不重新壓縮。
/// 只留下解碼需要的 APP0 與 APP14；不是 JPEG 時原樣傳回。
Uint8List stripJpegMetadata(Uint8List jpeg) {
  if (jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return jpeg;
  final out = BytesBuilder(copy: false)..add(jpeg.sublist(0, 2));
  var i = 2;
  while (i + 4 <= jpeg.length && jpeg[i] == 0xFF) {
    final marker = jpeg[i + 1];
    // 影像資料開始之後不會再有附加資料。
    if (marker == 0xDA) break;
    final end = i + 2 + (jpeg[i + 2] << 8 | jpeg[i + 3]);
    if (end > jpeg.length) break;
    final metadata = marker == 0xFE ||
        marker > 0xE0 && marker <= 0xEF && marker != 0xEE;
    if (!metadata) out.add(jpeg.sublist(i, end));
    i = end;
  }
  out.add(jpeg.sublist(i));
  return out.takeBytes();
}
