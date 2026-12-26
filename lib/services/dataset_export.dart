import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../imaging/jpeg_metadata.dart';
import 'assessment_store.dart';
import 'report_service.dart';

/// 把使用者確認過範圍的照片整理成 tools/prepare_dataset.py 讀得懂的格式。
///
/// 不含傷口名稱、日期與問卷；每支手機用一個隨機代號當成一個人，
/// 同一支手機的照片才不會同時出現在訓練與測試資料裡。
class DatasetExport {
  final AssessmentStore store;
  const DatasetExport(this.store);

  /// 回傳壓縮檔路徑與照片數。沒有照片時是 null。
  Future<({String path, int count})?> create() async {
    final files = <String, String>{};
    var count = 0;
    final person = await _person();
    for (final wound in await store.getCases()) {
      for (final a in await store.getAssessments(wound.id)) {
        final mask = a.maskPath;
        if (mask == null ||
            !await File(mask).exists() ||
            !await File(a.photoPath).exists()) {
          continue;
        }
        // 紀錄編號是拍攝時間，改用流水號。
        final name = '${++count}'.padLeft(4, '0');
        final base = p.join(p.dirname(a.photoPath), a.id);
        files['raw/$person/$name.jpg'] = a.photoPath;
        files['raw/$person/${name}_mask.png'] = mask;
        files['label/$person-$name.png'] = mask;
        for (final (suffix, target) in [
          ('_sam.png', 'sam/$person-$name.png'),
          ('_color.png', 'color/$person-$name.png'),
          ('_prompt.json', 'prompt/$person-$name.json'),
          ('_capture.json', 'capture/$person-$name.json'),
        ]) {
          if (await File('$base$suffix').exists()) {
            files[target] = '$base$suffix';
          }
        }
      }
    }
    if (count == 0) return null;
    final folder = await ReportService.emptyFolder();
    final path = p.join(folder.path, 'hera-dataset.zip');
    await Isolate.run(() async {
      final zip = ZipFileEncoder()..create(path);
      for (final MapEntry(key: name, value: source) in files.entries) {
        var bytes = await File(source).readAsBytes();
        if (name.endsWith('.jpg')) bytes = stripJpegMetadata(bytes);
        // 照片與遮罩都已經壓縮過，直接存放比較快。
        // 檔案時間固定，否則看得出拍攝日期。
        zip.addArchiveFile(ArchiveFile.noCompress(name, bytes.length, bytes)
          ..lastModTime = 0);
      }
      await zip.close();
    });
    return (path: path, count: count);
  }

  static Future<String> _person() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('dataset_person');
    if (saved != null) return saved;
    final random = Random.secure();
    final id = 'p${[
      for (var i = 0; i < 6; i++) random.nextInt(16).toRadixString(16),
    ].join()}';
    await prefs.setString('dataset_person', id);
    return id;
  }
}
