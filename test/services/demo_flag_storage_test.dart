import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/models/wound_record.dart';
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

  WoundRecord record(String id, {required bool isDemo}) => WoundRecord(
        id: id,
        woundProfileId: 'w1',
        capturedAt: DateTime(2026),
        imagePath: 'mock_$id.jpg',
        areaCm2: 3,
        tissue: const TissueComposition(
          redGranulationPct: 100,
          yellowSloughPct: 0,
          blackNecrosisPct: 0,
          yellowGreenPusPct: 0,
        ),
        status: HealingStatus.stagnant,
        isDemo: isDemo,
      );

  test('示範與真實紀錄存取後標記不變', () async {
    final storage = SqliteStorageService();
    await storage.saveRecord(record('demo', isDemo: true));
    await storage.saveRecord(record('real', isDemo: false));

    final flags = {
      for (final r in await storage.getRecords('w1')) r.id: r.isDemo,
    };
    expect(flags, {'demo': true, 'real': false});
  });

  test('版本 1 的資料庫升級後，舊紀錄保留並標成示範資料', () async {
    final old = await openDatabase(
      p.join(docs.path, 'wound_app.db'),
      version: 1,
      onCreate: (db, _) => db.execute('''
        CREATE TABLE wound_records (
          id TEXT PRIMARY KEY,
          wound_profile_id TEXT NOT NULL,
          captured_at TEXT NOT NULL,
          image_path TEXT NOT NULL,
          area_cm2 REAL NOT NULL,
          area_change_pct REAL,
          tissue_json TEXT NOT NULL,
          status TEXT NOT NULL,
          infection_safety_net_triggered INTEGER NOT NULL
        )
      '''),
    );
    await old.insert('wound_records', {
      'id': 'old',
      'wound_profile_id': 'w1',
      'captured_at': '2026-08-30T00:00:00.000',
      'image_path': 'mock_old.jpg',
      'area_cm2': 4.5,
      'tissue_json': '{"red":50,"yellow":20,"black":10,"yellowGreen":20}',
      'status': 'deteriorating',
      'infection_safety_net_triggered': 1,
    });
    await old.close();

    final migrated = await SqliteStorageService().getLatestRecord('w1');
    expect(migrated!.areaCm2, 4.5);
    expect(migrated.isDemo, true);
  });
}
