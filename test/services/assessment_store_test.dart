import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/services/assessment_store.dart';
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

  test('傷口檔案與紀錄存取後內容不變', () async {
    final store = AssessmentStore();
    final c = WoundCase(
      id: 'c1',
      label: '左膝',
      createdAt: DateTime(2026),
      injuredOn: DateTime(2025, 12, 31),
      type: WoundType.abrasion,
      baselineSkin: (r: 0.5, g: 0.3, b: 0.2),
      baselineForced: true,
    );
    await store.saveCase(c);
    final photo = p.join(docs.path, 'wound_photos', 'a.jpg');
    await store.saveAssessment(Assessment(
      id: 'a1',
      caseId: 'c1',
      measurement: Measurement(
        capturedAt: DateTime(2026, 1, 2),
        area: const AreaEstimate(
            method: AreaMethod.distance, pixels: 1234, cm2: 2.5, reliable: true),
        tissue: const {TissueClass.red: 0.7, TissueClass.pink: 0.3},
      ),
      symptoms: {WarningSymptom.pus},
      caveats: {Caveat.noFlatField},
      status: HealingStatus.deteriorating,
      reasons: ['問卷：有膿'],
      photoPath: photo,
    ));

    final reopened = AssessmentStore();
    final rc = (await reopened.getCases()).single;
    expect(rc.isReady, true);
    expect((rc.label, rc.type, rc.injuredOn, rc.baselineSkin, rc.baselineForced),
        (c.label, c.type, c.injuredOn, c.baselineSkin, true));
    final a = (await reopened.getAssessments('c1')).single;
    expect(a.measurement.area.cm2, 2.5);
    expect(a.measurement.area.method, AreaMethod.distance);
    expect(a.measurement.ratio(TissueClass.red), 0.7);
    expect(a.symptoms, {WarningSymptom.pus});
    expect(a.caveats, {Caveat.noFlatField});
    expect(a.photoPath, photo);
    expect(a.maskPath, isNull);
  });

  test('補光分布圖可以重複儲存', () async {
    final store = AssessmentStore();
    expect(await store.getFlatField(), isNull);
    await store.saveFlatField(Float32List.fromList([1, 2]));
    await store.saveFlatField(Float32List.fromList([0.5, 1.5, 1]));
    expect(await store.getFlatField(), [0.5, 1.5, 1]);
  });

  test('從版本 2 升級後保留舊檔案，缺的資料是空的', () async {
    final path = p.join(docs.path, AssessmentStore.fileName);
    final old = await openDatabase(
      path,
      version: 2,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE wound_profiles '
            '(id TEXT PRIMARY KEY, label TEXT NOT NULL, created_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE wound_records (id TEXT PRIMARY KEY)');
      },
    );
    await old.insert('wound_profiles',
        {'id': 'old', 'label': '舊傷口', 'created_at': '2026-08-30T00:00:00.000'});
    await old.insert('wound_records', {'id': 'r1'});
    await old.close();

    final store = AssessmentStore();
    final c = (await store.getCases()).single;
    expect(c.id, 'old');
    expect(c.label, '舊傷口');
    expect(c.isReady, false);
    expect(await store.getAssessments(c.id), isEmpty);
    final db = await openDatabase(path);
    expect(await db.query('wound_records'), hasLength(1));
  });
}
