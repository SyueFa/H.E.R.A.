/// 建檔時的曝光與白平衡。之後追蹤時沿用，照片之間才好比較。
/// 內容由 Android 端產生與解讀，這裡只負責保存。
class CameraSettings {
  final Map<String, Object?> values;
  const CameraSettings(this.values);

  int? get iso => values['iso'] as int?;
  int? get exposureNs => values['exposureNs'] as int?;

  static CameraSettings? from(Object? value) => value is Map
      ? CameraSettings(value.cast<String, Object?>())
      : null;
}
