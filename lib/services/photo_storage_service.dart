import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 把相機拍到的照片從暫存目錄複製到 App 專屬的文件目錄。
///
/// takePicture() 的檔案放在暫存目錄，系統空間不足或使用者清除快取時
/// 會被刪掉，不能直接當成歷史紀錄的照片來源。
class PhotoStorageService {
  static const folderName = 'wound_photos';

  /// 複製照片並回傳新的絕對路徑。
  Future<String> persist(String sourcePath) async {
    final docs = await getApplicationDocumentsDirectory();
    final folder = Directory(p.join(docs.path, folderName));
    await folder.create(recursive: true);

    final name =
        '${DateTime.now().microsecondsSinceEpoch}${p.extension(sourcePath)}';
    final saved = await File(sourcePath).copy(p.join(folder.path, name));
    return saved.path;
  }
}
