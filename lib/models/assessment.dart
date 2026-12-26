import '../body/body_location.dart';
import '../imaging/area_estimation.dart';
import '../imaging/color_math.dart';
import '../imaging/tissue_analysis.dart';
import 'camera_settings.dart';
import 'questionnaire.dart';
import 'healing_status.dart';

/// 傷口檔案的完整資料。
class WoundCase {
  final String id;
  final String label;
  final DateTime createdAt;

  /// 舊檔案沒有受傷日期與類型，畫面會要求補填。
  final DateTime? injuredOn;
  final WoundType? type;

  /// 健康皮膚的基準膚色（線性 RGB）。還沒拍基準照時是 null。
  final Rgb? baselineSkin;

  /// 拍基準照時的顏色處理方式，跟之後的照片不同就要重拍基準照。
  final String baselineColorId;

  /// 使用者略過顏色檢查，自行確認是皮膚。
  final bool baselineForced;

  /// 拍基準照時的曝光與白平衡，追蹤時沿用。
  final CameraSettings? baselineCamera;

  /// 在人體模型上的位置。沒有標記時是 null。
  final BodyLocation? location;

  const WoundCase({
    required this.id,
    required this.label,
    required this.createdAt,
    this.injuredOn,
    this.type,
    this.baselineSkin,
    this.baselineColorId = 'jpeg',
    this.baselineForced = false,
    this.baselineCamera,
    this.location,
  });

  bool get isReady =>
      injuredOn != null && type != null && baselineSkin != null;

  WoundCase copyWith({
    String? label,
    DateTime? injuredOn,
    WoundType? type,
    Rgb? baselineSkin,
    String? baselineColorId,
    bool? baselineForced,
    CameraSettings? baselineCamera,
    BodyLocation? location,
  }) =>
      WoundCase(
        id: id,
        label: label ?? this.label,
        createdAt: createdAt,
        injuredOn: injuredOn ?? this.injuredOn,
        type: type ?? this.type,
        baselineSkin: baselineSkin ?? this.baselineSkin,
        baselineColorId: baselineColorId ?? this.baselineColorId,
        baselineForced: baselineForced ?? this.baselineForced,
        // 重拍基準照時一起換掉，手機沒有回報就清空。
        baselineCamera:
            baselineSkin == null ? this.baselineCamera : baselineCamera,
        location: location ?? this.location,
      );
}

/// 判讀結果可信度的提醒，會跟燈號一起顯示。
enum Caveat {
  approximateColor('手機照片的顏色經過自動處理，只能近似'),
  noFlatField('還沒做補光校正，畫面邊緣的顏色可能偏暗'),
  forcedBaseline('基準膚色由使用者自行確認，沒有通過自動檢查'),
  noRealArea('沒有距離資料，面積只能跟同樣距離拍的照片比較'),
  experimentalDepth('AR 深度量測的準確度還沒驗證，面積僅供參考'),
  uncalibratedDistance('這支手機的距離沒有校正過，面積可能有誤差'),
  surroundingSkinChanged('傷口周圍的膚色跟基準照差很多，請留意是否紅腫');

  final String message;
  const Caveat(this.message);
}

/// 一次追蹤的量測值。
class Measurement {
  final DateTime capturedAt;
  final AreaEstimate area;
  final Map<TissueClass, double> tissue;

  /// 另外用 ARCore 深度量到的面積。沒有量時是 null。
  final double? depthCm2;

  const Measurement({
    required this.capturedAt,
    required this.area,
    required this.tissue,
    this.depthCm2,
  });

  Measurement withDepth(double cm2) => Measurement(
      capturedAt: capturedAt, area: area, tissue: tissue, depthCm2: cm2);

  /// 用 [method] 量到的面積，只能跟同一種方法的數值比較。
  double? areaBy(AreaMethod method) {
    final value = switch (method) {
      AreaMethod.depth => depthCm2,
      _ when area.method != method => null,
      AreaMethod.distance => area.cm2,
      AreaMethod.pixels => area.pixels.toDouble(),
    };
    return value != null && value > 0 ? value : null;
  }

  /// 由準到不準。深度會修正弧度與傾斜，其次是單一距離，最後才是像素數。
  static const _preferred = [
    AreaMethod.depth, AreaMethod.distance, AreaMethod.pixels,
  ];

  /// 跟 [past]（由舊到新）比較時要用的方法：優先選上一次也有的，
  /// 其次是以前有過的，都沒有就用這次最準的。
  AreaMethod trendMethod(List<Measurement> past) {
    final mine = _preferred.where((m) => areaBy(m) != null).toList();
    return mine.where((m) => past.lastOrNull?.areaBy(m) != null).firstOrNull ??
        mine.where((m) => past.any((p) => p.areaBy(m) != null)).firstOrNull ??
        mine.firstOrNull ??
        area.method;
  }

  double ratio(TissueClass c) => tissue[c] ?? 0;
}

/// 存進資料庫的一次追蹤。
class Assessment {
  final String id;
  final String caseId;
  final Measurement measurement;
  final Set<WarningSymptom> symptoms;
  final Set<Caveat> caveats;
  final HealingStatus status;
  final List<String> reasons;
  final String photoPath;
  final String? maskPath;

  const Assessment({
    required this.id,
    required this.caseId,
    required this.measurement,
    required this.symptoms,
    required this.caveats,
    required this.status,
    required this.reasons,
    required this.photoPath,
    this.maskPath,
  });

  double? get depthCm2 => measurement.depthCm2;

  Assessment copyWith({
    Measurement? measurement,
    Set<Caveat>? caveats,
    HealingStatus? status,
    List<String>? reasons,
  }) =>
      Assessment(
        id: id,
        caseId: caseId,
        measurement: measurement ?? this.measurement,
        symptoms: symptoms,
        caveats: caveats ?? this.caveats,
        status: status ?? this.status,
        reasons: reasons ?? this.reasons,
        photoPath: photoPath,
        maskPath: maskPath,
      );
}
