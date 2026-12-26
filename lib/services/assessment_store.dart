import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../body/body_location.dart';
import '../imaging/area_estimation.dart';
import '../imaging/tissue_analysis.dart';
import '../models/assessment.dart';
import '../models/camera_settings.dart';
import '../models/questionnaire.dart';
import '../models/healing_status.dart';

/// 每天的提醒，[minutes] 是從午夜起算的分鐘數。
typedef Reminder = ({String caseId, String label, int minutes});

/// 傷口檔案與追蹤紀錄的本機資料庫。
///
/// 跟舊版共用同一個檔案。舊的 wound_records 全部是示範用的亂數，
/// 不會帶進新的紀錄表，但保留在資料庫裡不刪除。
class AssessmentStore {
  static const fileName = 'wound_app.db';
  static const version = 9;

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
        await _addVersion6(db);
        await _addVersion7(db);
        await _addVersion8(db);
        await _addVersion9(db);
      },
      onUpgrade: (db, oldVersion, _) async {
        if (oldVersion < 3) await _addVersion3(db);
        if (oldVersion < 4) await _addVersion4(db);
        if (oldVersion < 5) await _addVersion5(db);
        if (oldVersion < 6) await _addVersion6(db);
        if (oldVersion < 7) await _addVersion7(db);
        if (oldVersion < 8) await _addVersion8(db);
        if (oldVersion < 9) await _addVersion9(db);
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

  Future<void> _addVersion6(Database db) async {
    await db.execute('''
      CREATE TABLE care_reminders (
        case_id TEXT NOT NULL,
        minutes INTEGER NOT NULL,
        PRIMARY KEY (case_id, minutes)
      )
    ''');
    await db.execute('''
      CREATE TABLE care_log (
        case_id TEXT NOT NULL,
        done_at TEXT NOT NULL,
        PRIMARY KEY (case_id, done_at)
      )
    ''');
  }

  Future<void> _addVersion7(Database db) =>
      db.execute('ALTER TABLE wound_profiles ADD COLUMN location TEXT');

  Future<void> _addVersion8(Database db) =>
      db.execute('ALTER TABLE wound_profiles ADD COLUMN baseline_camera TEXT');

  Future<void> _addVersion9(Database db) => db.execute('''
        CREATE TABLE visit_reminders (
          case_id TEXT PRIMARY KEY,
          minutes INTEGER NOT NULL
        )
      ''');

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
        'baseline_camera': c.baselineCamera == null
            ? null
            : jsonEncode(c.baselineCamera!.values),
        'location':
            c.location == null ? null : jsonEncode(c.location!.toJson()),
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

  /// 新增紀錄，或更新同一筆（例如補上 AR 量測）。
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
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 擦藥提醒。
  Future<List<Reminder>> getReminders() => _reminders('care_reminders');

  /// 看醫生的提醒。
  Future<List<Reminder>> getVisitReminders() => _reminders('visit_reminders');

  /// [minutes] 是 null 時取消提醒。
  Future<void> saveVisitReminder(String caseId, int? minutes) async {
    final db = await _database;
    if (minutes == null) {
      await db.delete('visit_reminders',
          where: 'case_id = ?', whereArgs: [caseId]);
    } else {
      await db.insert(
        'visit_reminders',
        {'case_id': caseId, 'minutes': minutes},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<List<Reminder>> _reminders(String table) async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT r.case_id, p.label, r.minutes
      FROM $table r JOIN wound_profiles p ON p.id = r.case_id
      ORDER BY r.minutes, p.created_at
    ''');
    return [
      for (final r in rows)
        (
          caseId: r['case_id'] as String,
          label: r['label'] as String,
          minutes: r['minutes'] as int,
        ),
    ];
  }

  Future<void> saveReminders(String caseId, List<int> minutes) async {
    final db = await _database;
    await db.transaction((txn) async {
      await txn.delete('care_reminders',
          where: 'case_id = ?', whereArgs: [caseId]);
      for (final m in minutes) {
        await txn.insert('care_reminders', {'case_id': caseId, 'minutes': m});
      }
    });
  }

  /// 擦藥紀錄，由新到舊。
  Future<List<DateTime>> getCareLog(String caseId) async {
    final db = await _database;
    final rows = await db.query('care_log',
        where: 'case_id = ?', whereArgs: [caseId], orderBy: 'done_at DESC');
    return [for (final r in rows) DateTime.parse(r['done_at'] as String)];
  }

  Future<void> addCareLog(String caseId, DateTime at) async {
    final db = await _database;
    await db.insert(
        'care_log', {'case_id': caseId, 'done_at': at.toIso8601String()});
  }

  Future<void> removeCareLog(String caseId, DateTime at) async {
    final db = await _database;
    await db.delete('care_log',
        where: 'case_id = ? AND done_at = ?',
        whereArgs: [caseId, at.toIso8601String()]);
  }

  /// 刪除傷口檔案與它的所有紀錄、照片、提醒。無法復原。
  Future<void> deleteCase(String caseId) async {
    final db = await _database;
    final records = await getAssessments(caseId);
    await db.transaction((txn) async {
      for (final table in [
        'assessments', 'care_reminders', 'care_log', 'visit_reminders',
      ]) {
        await txn.delete(table, where: 'case_id = ?', whereArgs: [caseId]);
      }
      await txn.delete('wound_profiles', where: 'id = ?', whereArgs: [caseId]);
    });
    for (final a in records) {
      // 遮罩、提示點等附屬檔案都以紀錄編號開頭。
      final folder = File(a.photoPath).parent;
      if (!folder.existsSync()) continue;
      await for (final file in folder.list()) {
        final name = p.basename(file.path);
        if (name == '${a.id}.jpg' || name.startsWith('${a.id}_')) {
          await file.delete();
        }
      }
    }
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
      baselineCamera: r['baseline_camera'] == null
          ? null
          : CameraSettings.from(jsonDecode(r['baseline_camera'] as String)),
      location: r['location'] == null
          ? null
          : BodyLocation.fromJson(jsonDecode(r['location'] as String)
              as Map<String, dynamic>),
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
        depthCm2: (r['depth_cm2'] as num?)?.toDouble(),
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
    );
  }
}
