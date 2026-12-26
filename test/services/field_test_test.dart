import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/services/assessment_store.dart';
import 'package:hera/services/dataset_export.dart';
import 'package:hera/services/field_trials.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory docs;

  setUp(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    SharedPreferences.setMockInitialValues({});
    docs = Directory.systemTemp.createTempSync('hera_field_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => docs.path,
    );
  });

  FieldTrial trial(double? cm2, {List<String> retakes = const []}) =>
      FieldTrial(
        at: DateTime(2026), method: FieldTrial.photo, phone: 'a/b, "c"',
        knownCm2: 4, knownDistanceCm: 20, cm2: cm2, distanceCm: 22,
        retakes: retakes, details: const {'raw': true},
      );

  test('統計誤差中位數與重拍率，沒有面積的不計入誤差', () {
    final s = FieldTrialLog.summarize([
      trial(4.4), trial(3.2, retakes: ['moved', 'tooBright']), trial(null),
    ]);
    expect(s.count, 3);
    expect(s.areaError, closeTo(0.15, 1e-9));
    expect(s.worstAreaError, closeTo(0.2, 1e-9));
    expect(s.distanceError, closeTo(0.1, 1e-9));
    expect(s.retakeRate, 2 / 5);
    expect(FieldTrialLog.summarize(const []).areaError, isNull);
  });

  test('紀錄存取後不變，CSV 欄位數一致且會處理逗號與引號', () async {
    final log = FieldTrialLog();
    expect(await log.load(), isEmpty);
    await log.add(trial(4.4, retakes: ['moved']));
    await log.add(trial(null));
    final trials = await log.load();
    expect([for (final t in trials) t.cm2], [4.4, null]);
    expect(trials.first.retakes, ['moved']);
    final lines = FieldTrialLog.toCsv(trials).split('\n');
    expect(lines, hasLength(3));
    expect(lines[1], contains('"a/b, ""c"""'));
    expect(lines[2].replaceAll('a/b, ', '').split(',').length,
        lines[0].split(',').length);
    await log.clear();
    expect(await log.load(), isEmpty);
  });

  test('匯出的照片用代號命名，不含名稱與時間', () async {
    final store = AssessmentStore();
    expect(await DatasetExport(store).create(), isNull);
    await store.saveCase(
        WoundCase(id: 'case', label: '左膝秘密', createdAt: DateTime(2026)));
    final photos = Directory(p.join(docs.path, 'wound_photos'))..createSync();
    for (final id in ['1700000000001', '1700000000002']) {
      final complete = id.endsWith('1');
      for (final name in [
        '$id.jpg',
        if (complete) ...['${id}_mask.png', '${id}_sam.png'],
      ]) {
        File(p.join(photos.path, name)).writeAsStringSync(name);
      }
      await store.saveAssessment(Assessment(
        id: id, caseId: 'case',
        measurement: Measurement(
          capturedAt: DateTime(2026),
          area: const AreaEstimate(
              method: AreaMethod.pixels, pixels: 1, cm2: null, reliable: false),
          tissue: const {},
        ),
        symptoms: const {}, caveats: const {},
        status: HealingStatus.stagnant, reasons: const [],
        photoPath: p.join(photos.path, '$id.jpg'),
        maskPath: p.join(photos.path, '${id}_mask.png'),
      ));
    }
    final result = (await DatasetExport(store).create())!;
    expect(result.count, 1);
    final zip = ZipDecoder().decodeBytes(File(result.path).readAsBytesSync());
    final names = [for (final f in zip) f.name]..sort();
    expect(names, hasLength(4));
    expect({for (final f in zip) f.lastModTime}, hasLength(1));
    expect(zip.first.lastModDateTime.year, isNot(DateTime.now().year));
    final person = names.last.split('/')[0] == 'sam'
        ? names.last.split('/')[1].split('-')[0]
        : '';
    expect(names, [
      'label/$person-0001.png', 'raw/$person/0001.jpg',
      'raw/$person/0001_mask.png', 'sam/$person-0001.png',
    ]);
    expect(zip.findFile('raw/$person/0001.jpg')!.readBytes(),
        '1700000000001.jpg'.codeUnits);
  });
}
