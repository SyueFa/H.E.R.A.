import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/models/wound_record.dart';
import 'package:hera/services/photo_storage_service.dart';
import 'package:hera/services/sqlite_storage_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory docs;

  setUp(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    docs = Directory.systemTemp.createTempSync('hera_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => docs.path,
    );
  });

  WoundRecord record(String imagePath) => WoundRecord(
        id: imagePath,
        woundProfileId: 'w1',
        capturedAt: DateTime(2026),
        imagePath: imagePath,
        areaCm2: 3,
        tissue: const TissueComposition(
          redGranulationPct: 100,
          yellowSloughPct: 0,
          blackNecrosisPct: 0,
          yellowGreenPusPct: 0,
        ),
        status: HealingStatus.stagnant,
      );

  test('暫存照片被清掉後，複製的照片仍然存在', () async {
    final cache = File(p.join(docs.path, 'cache.jpg'))..writeAsBytesSync([1, 2, 3]);
    final saved = await PhotoStorageService().persist(cache.path);
    cache.deleteSync();

    expect(File(saved).readAsBytesSync(), [1, 2, 3]);
    expect(p.extension(saved), '.jpg');
  });

  test('文件目錄搬家後，紀錄仍指向新位置的照片', () async {
    final before = SqliteStorageService();
    final oldPath = p.join(docs.path, PhotoStorageService.folderName, 'a.jpg');
    await before.saveRecord(record(oldPath));
    expect((await before.getLatestRecord('w1'))!.imagePath, oldPath);

    // 模擬 iOS 更新 App 後文件目錄路徑改變。
    final moved = Directory.systemTemp.createTempSync('hera_moved_');
    File(p.join(docs.path, 'wound_app.db')).copySync(p.join(moved.path, 'wound_app.db'));
    docs = moved;

    final after = await SqliteStorageService().getLatestRecord('w1');
    expect(after!.imagePath,
        p.join(moved.path, PhotoStorageService.folderName, 'a.jpg'));
  });

  test('模擬拍照與舊的絕對路徑維持原樣', () async {
    final storage = SqliteStorageService();
    final legacy = p.join(Directory.systemTemp.path, 'legacy_cache', 'b.jpg');
    for (final path in ['mock_no_camera_1.jpg', legacy]) {
      await storage.saveRecord(record(path));
    }
    final paths = (await storage.getRecords('w1')).map((r) => r.imagePath);
    expect(paths, unorderedEquals(['mock_no_camera_1.jpg', legacy]));
  });
}
