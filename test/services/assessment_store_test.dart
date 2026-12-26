import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/body/body_location.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/camera_settings.dart';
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
      baselineCamera: const CameraSettings({
        'phone': 'a/b', 'iso': 100, 'exposureNs': 10000000,
        'gains': [1.5, 1.0, 1.0, 2.0],
      }),
      location: const BodyLocation(
          BodyPart.leftKnee, (x: 0.1, y: 0.52, z: 0.06), 0.9),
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
    expect(rc.baselineCamera!.values, c.baselineCamera!.values);
    expect((rc.location!.label, rc.location!.point),
        ('左膝', (x: 0.1, y: 0.52, z: 0.06)));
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

    // 補上 AR 量測時更新同一筆，不會多出一筆。
    await reopened.saveAssessment(a.copyWith(
        measurement: a.measurement.withDepth(2.2), reasons: ['面積縮小']));
    final updated = (await reopened.getAssessments('c1')).single;
    expect((updated.depthCm2, updated.measurement.area.cm2), (2.2, 2.5));
    expect(updated.reasons, ['面積縮小']);
    expect(updated.symptoms, a.symptoms);
  });

  test('提醒與擦藥紀錄各自屬於自己的傷口', () async {
    final store = AssessmentStore();
    for (final (id, day) in [('a', 1), ('b', 2)]) {
      await store.saveCase(
          WoundCase(id: id, label: '傷口$id', createdAt: DateTime(2026, 1, day)));
    }
    await store.saveReminders('a', [540, 1260]);
    await store.saveReminders('b', [540]);
    await store.saveReminders('a', [540]);
    expect(await store.getReminders(), [
      (caseId: 'a', label: '傷口a', minutes: 540),
      (caseId: 'b', label: '傷口b', minutes: 540),
    ]);

    // 就醫提醒跟擦藥提醒分開，每個傷口最多一個。
    await store.saveVisitReminder('a', 600);
    await store.saveVisitReminder('a', 660);
    expect(await store.getVisitReminders(),
        [(caseId: 'a', label: '傷口a', minutes: 660)]);
    expect(await store.getReminders(), hasLength(2));
    await store.saveVisitReminder('a', null);
    expect(await store.getVisitReminders(), isEmpty);

    final first = DateTime(2026, 1, 3, 9), second = DateTime(2026, 1, 3, 21);
    await store.addCareLog('a', first);
    await store.addCareLog('a', second);
    expect(await store.getCareLog('a'), [second, first]);
    await store.removeCareLog('a', second);
    expect(await store.getCareLog('a'), [first]);
    expect(await store.getCareLog('b'), isEmpty);
  });

  test('刪除檔案時只刪自己的紀錄與照片', () async {
    final store = AssessmentStore();
    final photos = Directory(p.join(docs.path, 'wound_photos'))..createSync();
    for (final id in ['1', '12']) {
      await store.saveCase(
          WoundCase(id: 'case$id', label: id, createdAt: DateTime(2026)));
      await store.saveReminders('case$id', [540]);
      await store.addCareLog('case$id', DateTime(2026));
      for (final name in ['$id.jpg', '${id}_mask.png', '${id}_prompt.json']) {
        File(p.join(photos.path, name)).writeAsStringSync('x');
      }
      await store.saveAssessment(Assessment(
        id: id,
        caseId: 'case$id',
        measurement: Measurement(
          capturedAt: DateTime(2026),
          area: const AreaEstimate(
              method: AreaMethod.pixels, pixels: 1, cm2: null, reliable: false),
          tissue: const {},
        ),
        symptoms: const {},
        caveats: const {},
        status: HealingStatus.stagnant,
        reasons: const [],
        photoPath: p.join(photos.path, '$id.jpg'),
      ));
    }
    await store.saveVisitReminder('case1', 540);
    await store.deleteCase('case1');
    expect(await store.getVisitReminders(), isEmpty);
    expect((await store.getCases()).single.id, 'case12');
    expect(await store.getAssessments('case1'), isEmpty);
    expect(await store.getAssessments('case12'), hasLength(1));
    expect((await store.getReminders()).single.caseId, 'case12');
    expect(await store.getCareLog('case1'), isEmpty);
    expect(photos.listSync().map((f) => p.basename(f.path)).toSet(),
        {'12.jpg', '12_mask.png', '12_prompt.json'});
  });

  test('重拍基準照時換掉舊的曝光設定，改名時保留', () {
    final c = WoundCase(
      id: 'c', label: 'a', createdAt: DateTime(2026),
      baselineSkin: (r: 0.5, g: 0.3, b: 0.2),
      baselineCamera: const CameraSettings({'iso': 100}),
    );
    expect(c.copyWith(label: 'b').baselineCamera!.iso, 100);
    expect(c.copyWith(baselineSkin: (r: 0.4, g: 0.3, b: 0.2)).baselineCamera,
        isNull);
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
