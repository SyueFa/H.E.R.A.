import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/jpeg_metadata.dart';
import 'package:image/image.dart' as img;

void main() {
  test('移除拍攝時間但畫面不變', () {
    final image = img.Image(width: 32, height: 16);
    for (final p in image) {
      p.setRgb(p.x * 8, p.y * 16, 90);
    }
    image.exif.imageIfd['DateTime'] = '2026:01:02 03:04:05';
    final before = img.encodeJpg(image);
    expect(latin1.decode(before), contains('2026:01:02'));
    final after = stripJpegMetadata(before);
    expect(latin1.decode(after), isNot(contains('2026:01:02')));
    expect(img.decodeJpg(after)!.getBytes(), img.decodeJpg(before)!.getBytes());
  });

  test('不是 JPEG 或內容不完整時不會出錯', () {
    for (final bytes in [<int>[], [1, 2, 3, 4], [0xFF, 0xD8, 0xFF, 0xE1, 9, 9]]) {
      expect(stripJpegMetadata(Uint8List.fromList(bytes)), bytes);
    }
  });
}
