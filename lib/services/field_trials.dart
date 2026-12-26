import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 一次實測：用已知大小的東西檢查量測準不準。
class FieldTrial {
  static const photo = 'photo', ar = 'ar';

  final DateTime at;
  final String method, phone;
  final double knownCm2;
  final double? knownDistanceCm, cm2, distanceCm;

  /// 成功之前重拍的原因。
  final List<String> retakes;

  /// 其他數據，例如補光佔比、花費時間。
  final Map<String, Object?> details;

  const FieldTrial({
    required this.at,
    required this.method,
    required this.phone,
    required this.knownCm2,
    this.knownDistanceCm,
    this.cm2,
    this.distanceCm,
    this.retakes = const [],
    this.details = const {},
  });

  /// 面積誤差比例，正值是量得太大。
  double? get areaError => cm2 == null ? null : cm2! / knownCm2 - 1;
  double? get distanceError => distanceCm == null || knownDistanceCm == null
      ? null
      : distanceCm! / knownDistanceCm! - 1;

  Map<String, Object?> toJson() => {
        'at': at.toIso8601String(),
        'method': method,
        'phone': phone,
        'known_cm2': knownCm2,
        'known_distance_cm': knownDistanceCm,
        'cm2': cm2,
        'distance_cm': distanceCm,
        'retakes': retakes,
        'details': details,
      };

  static FieldTrial fromJson(Map<String, dynamic> r) {
    double? number(String key) => (r[key] as num?)?.toDouble();
    return FieldTrial(
      at: DateTime.parse(r['at'] as String),
      method: r['method'] as String,
      phone: r['phone'] as String,
      knownCm2: number('known_cm2')!,
      knownDistanceCm: number('known_distance_cm'),
      cm2: number('cm2'),
      distanceCm: number('distance_cm'),
      retakes: (r['retakes'] as List).cast<String>(),
      details: r['details'] as Map<String, dynamic>,
    );
  }
}

typedef TrialSummary = ({
  int count,
  double? areaError,
  double? worstAreaError,
  double? distanceError,
  double retakeRate,
});

/// 實測紀錄，存在手機上，一行一筆。
class FieldTrialLog {
  Future<File> _file() async => File(p.join(
      (await getApplicationDocumentsDirectory()).path, 'field_trials.jsonl'));

  Future<List<FieldTrial>> load() async {
    final file = await _file();
    if (!await file.exists()) return [];
    return [
      for (final line in await file.readAsLines())
        if (line.isNotEmpty)
          FieldTrial.fromJson(jsonDecode(line) as Map<String, dynamic>),
    ];
  }

  Future<void> add(FieldTrial trial) async => (await _file()).writeAsString(
      '${jsonEncode(trial.toJson())}\n',
      mode: FileMode.append, flush: true);

  Future<void> clear() async {
    final file = await _file();
    if (await file.exists()) await file.delete();
  }

  /// 誤差取絕對值的中位數；重拍率是沒成功的次數佔全部拍攝次數。
  static TrialSummary summarize(List<FieldTrial> trials) {
    double? middle(Iterable<double?> values) {
      final sorted = [for (final v in values.nonNulls) v.abs()]..sort();
      if (sorted.isEmpty) return null;
      final n = sorted.length;
      return (sorted[(n - 1) ~/ 2] + sorted[n ~/ 2]) / 2;
    }

    final areas = [for (final t in trials) ?t.areaError?.abs()]..sort();
    final failed = trials.fold(0, (sum, t) => sum + t.retakes.length);
    return (
      count: trials.length,
      areaError: middle(trials.map((t) => t.areaError)),
      worstAreaError: areas.lastOrNull,
      distanceError: middle(trials.map((t) => t.distanceError)),
      retakeRate: trials.isEmpty ? 0 : failed / (failed + trials.length),
    );
  }

  static String toCsv(List<FieldTrial> trials) {
    final extra = {for (final t in trials) ...t.details.keys}.toList()..sort();
    String cell(Object? v) {
      final text = v is double ? v.toStringAsFixed(4) : '${v ?? ''}';
      return text.contains(RegExp('[",\n]'))
          ? '"${text.replaceAll('"', '""')}"'
          : text;
    }

    return [
      [
        '時間', '方法', '手機', '實際面積cm2', '量到面積cm2', '面積誤差',
        '實際距離cm', '量到距離cm', '距離誤差', '重拍原因', ...extra,
      ].map(cell).join(','),
      for (final t in trials)
        [
          t.at.toIso8601String(), t.method, t.phone, t.knownCm2, t.cm2,
          t.areaError, t.knownDistanceCm, t.distanceCm, t.distanceError,
          t.retakes.join('|'),
          for (final key in extra) t.details[key],
        ].map(cell).join(','),
    ].join('\n');
  }
}
