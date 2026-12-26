import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 傷口照片與遮罩存在 App 專屬的文件目錄。
///
/// 相機的暫存照片隨時可能被系統清掉，不能當成歷史紀錄的來源。
class PhotoStorageService {
  static const folderName = 'wound_photos';

  Future<String> save(String name, Uint8List bytes) async {
    final docs = await getApplicationDocumentsDirectory();
    final folder = Directory(p.join(docs.path, folderName));
    await folder.create(recursive: true);
    final file = File(p.join(folder.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// 分析完就刪掉連拍的暫存照片，不在快取裡留下傷口影像。
  Future<void> deleteTemporary(Iterable<String> paths) async {
    for (final path in paths) {
      try {
        await File(path).delete();
      } on FileSystemException catch (_) {}
    }
  }
}
