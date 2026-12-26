import 'dart:convert';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../imaging/area_estimation.dart';
import '../imaging/tissue_analysis.dart';
import '../models/assessment.dart';
import '../models/questionnaire.dart';
import '../models/healing_status.dart';

/// 傷口檔案與追蹤紀錄的本機資料庫。
///
/// 跟舊版共用同一個檔案。舊的 wound_records 全部是示範用的亂數，
/// 不會帶進新的紀錄表，但保留在資料庫裡不刪除。
class AssessmentStore {
  static const fileName = 'wound_app.db';
  static const version = 5;

  Future<Database>? _opening;
  late String _docsPath;

  Future<Database> get _database => _opening ??= _open();

  Future<Database> _open() async {
    _docsPath = (await getApplicationDocumentsDirectory()).path;
    return openDatabase(
      p.join(_docsPath, fileName),
      version: version,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE wound_profiles (
            id TEXT PRIMARY KEY,
            label TEXT NOT NULL,
            created_at TEXT NOT NULL
          )
        ''');
        await _addVersion3(db);
        await _addVersion4(db);
        await _addVersion5(db);
      },
      onUpgrade: (db, oldVersion, _) async {
        if (oldVersion < 3) await _addVersion3(db);
        if (oldVersion < 4) await _addVersion4(db);
        if (oldVersion < 5) await _addVersion5(db);
      },
    );
  }

  Future<void> _addVersion3(Database db) async {
    for (final column in [
      'injured_on TEXT',
      'type TEXT',
      'baseline_skin TEXT',
      'baseline_forced INTEGER NOT NULL DEFAULT 0',
    ]) {
      await db.execute('ALTER TABLE wound_profiles ADD COLUMN $column');
    }
    await db.execute('''
      CREATE TABLE assessments (
        id TEXT PRIMARY KEY,
        case_id TEXT NOT NULL,
        captured_at TEXT NOT NULL,
        area_method TEXT NOT NULL,
        area_pixels INTEGER NOT NULL,
        area_cm2 REAL,
        area_reliable INTEGER NOT NULL,
        tissue TEXT NOT NULL,
        symptoms TEXT NOT NULL,
        caveats TEXT NOT NULL,
        status TEXT NOT NULL,
        reasons TEXT NOT NULL,
        photo_path TEXT NOT NULL,
        mask_path TEXT
      )
    ''');
    await db.execute(
        'CREATE INDEX assessments_case ON assessments (case_id, captured_at)');
    await db.execute('''
      CREATE TABLE device_calibration (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        flat_field BLOB NOT NULL
      )
    ''');
  }

  Future<void> _addVersion4(Database db) => db.execute(
      "ALTER TABLE wound_profiles ADD COLUMN "
      "baseline_color_id TEXT NOT NULL DEFAULT 'jpeg'");

  Future<void> _addVersion5(Database db) =>
      db.execute('ALTER TABLE assessments ADD COLUMN depth_cm2 REAL');

  Future<List<WoundCase>> getCases() async {
    final db = await _database;
    final rows = await db.query('wound_profiles', orderBy: 'created_at DESC');
    return rows.map(_toCase).toList();
  }

  Future<void> saveCase(WoundCase c) async {
    final db = await _database;
    final skin = c.baselineSkin;
    await db.insert(
      'wound_profiles',
      {
        'id': c.id,
        'label': c.label,
        'created_at': c.createdAt.toIso8601String(),
        'injured_on': c.injuredOn?.toIso8601String(),
        'type': c.type?.name,
        'baseline_skin':
            skin == null ? null : jsonEncode([skin.r, skin.g, skin.b]),
        'baseline_color_id': c.baselineColorId,
        'baseline_forced': c.baselineForced ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 由舊到新排序。
  Future<List<Assessment>> getAssessments(String caseId) async {
    final db = await _database;
    final rows = await db.query(
      'assessments',
      where: 'case_id = ?',
      whereArgs: [caseId],
      orderBy: 'captured_at ASC',
    );
    return rows.map(_toAssessment).toList();
  }

  Future<void> saveAssessment(Assessment a) async {
    final db = await _database;
    final m = a.measurement;
    await db.insert('assessments', {
      'id': a.id,
      'case_id': a.caseId,
      'captured_at': m.capturedAt.toIso8601String(),
      'area_method': m.area.method.name,
      'area_pixels': m.area.pixels,
      'area_cm2': m.area.cm2,
      'area_reliable': m.area.reliable ? 1 : 0,
      'tissue': jsonEncode(m.tissue.map((k, v) => MapEntry(k.name, v))),
      'symptoms': jsonEncode([for (final s in a.symptoms) s.name]),
      'caveats': jsonEncode([for (final c in a.caveats) c.name]),
      'status': a.status.name,
      'reasons': jsonEncode(a.reasons),
      'photo_path': _toStored(a.photoPath),
      'mask_path': a.maskPath == null ? null : _toStored(a.maskPath!),
      'depth_cm2': a.depthCm2,
    });
  }

  Future<void> saveDepthArea(String assessmentId, double cm2) async {
    final db = await _database;
    await db.update('assessments', {'depth_cm2': cm2},
        where: 'id = ?', whereArgs: [assessmentId]);
  }

  /// 補光分布圖跟著手機走，不屬於任何一個傷口。
  Future<Float32List?> getFlatField() async {
    final db = await _database;
    final rows = await db.query('device_calibration');
    if (rows.isEmpty) return null;
    // 複製一份，確保位元組對齊到 4 的倍數。
    final bytes = Uint8List.fromList(rows.first['flat_field'] as Uint8List);
    return bytes.buffer.asFloat32List();
  }

  Future<void> saveFlatField(Float32List field) async {
    final db = await _database;
    await db.insert(
      'device_calibration',
      {
        'id': 1,
        'flat_field':
            field.buffer.asUint8List(field.offsetInBytes, field.lengthInBytes),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // iOS 更新 App 後文件目錄的絕對路徑可能改變，所以只存相對路徑。
  String _toStored(String path) =>
      p.isWithin(_docsPath, path) ? p.relative(path, from: _docsPath) : path;
  String _toAbsolute(String stored) =>
      p.isAbsolute(stored) ? stored : p.join(_docsPath, stored);

  WoundCase _toCase(Map<String, Object?> r) {
    final skin = r['baseline_skin'] as String?;
    final rgb = skin == null
        ? null
        : (jsonDecode(skin) as List).map((v) => (v as num).toDouble()).toList();
    return WoundCase(
      id: r['id'] as String,
      label: r['label'] as String,
      createdAt: DateTime.parse(r['created_at'] as String),
      injuredOn: r['injured_on'] == null
          ? null
          : DateTime.parse(r['injured_on'] as String),
      type: r['type'] == null
          ? null
          : WoundType.values.byName(r['type'] as String),
      baselineSkin: rgb == null ? null : (r: rgb[0], g: rgb[1], b: rgb[2]),
      baselineColorId: r['baseline_color_id'] as String,
      baselineForced: r['baseline_forced'] == 1,
    );
  }

  Assessment _toAssessment(Map<String, Object?> r) {
    List<String> strings(String column) =>
        (jsonDecode(r[column] as String) as List).cast<String>();
    final tissue = jsonDecode(r['tissue'] as String) as Map<String, dynamic>;
    return Assessment(
      id: r['id'] as String,
      caseId: r['case_id'] as String,
      measurement: Measurement(
        capturedAt: DateTime.parse(r['captured_at'] as String),
        area: AreaEstimate(
          method: AreaMethod.values.byName(r['area_method'] as String),
          pixels: r['area_pixels'] as int,
          cm2: (r['area_cm2'] as num?)?.toDouble(),
          reliable: r['area_reliable'] == 1,
        ),
        tissue: {
          for (final c in TissueClass.values)
            c: (tissue[c.name] as num? ?? 0).toDouble(),
        },
      ),
      symptoms: {
        for (final s in strings('symptoms')) WarningSymptom.values.byName(s),
      },
      caveats: {for (final c in strings('caveats')) Caveat.values.byName(c)},
      status: HealingStatus.values.byName(r['status'] as String),
      reasons: strings('reasons'),
      photoPath: _toAbsolute(r['photo_path'] as String),
      maskPath: r['mask_path'] == null
          ? null
          : _toAbsolute(r['mask_path'] as String),
      depthCm2: (r['depth_cm2'] as num?)?.toDouble(),
    );
  }
}
