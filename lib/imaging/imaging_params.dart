/// 影像處理用到的所有門檻。
///
/// 全部是暫定值，還沒有用實拍照片校正。集中放在這裡，之後調整時
/// 只需要改這個檔案。
abstract final class ImagingParams {
  /// 分析用影像的長邊像素數。再大只會變慢，傷口邊界不會更準。
  static const workingLongSide = 800;

  // RAW 顯影後的亮度調整：讓較亮的像素落在固定亮度，才能沿用同一組門檻
  static const rawExposurePercentile = 0.95;
  static const rawExposureTarget = 0.7;
  static const rawMaxGain = 8.0;

  // 反光與截斷
  static const saturatedLevel = 250;
  static const glareMinValue = 0.88;
  static const glareMaxSaturation = 0.18;
  static const glareLocalContrast = 1.25;

  // 連拍對齊
  static const maxShiftRatio = 0.08;
  static const minAlignmentScore = 0.35;
  static const minTexture = 0.004;

  // 補光差分
  static const minTorchRatio = 0.35;
  static const maxAmbientDrift = 0.15;

  // 皮膚基準照檢查
  static const maxExcludedRatioSkin = 0.25;
  static const minSkinLuminance = 0.02;
  static const maxSkinDeltaESpread = 8.0;

  // 找邊界
  static const ringExpandRatio = 0.25;

  /// 門檻由照片自己決定，低於這個值的色差視為皮膚本身的紋理。
  static const deltaEMin = 5.0;

  /// 算色差時亮度差只算一半，陰影才不會被當成傷口。
  static const lightnessWeight = 0.5;

  /// 框框中央這個比例的範圍一定要碰到，避免把角落的衣物或背景當成傷口。
  static const centralRatio = 0.6;
  static const minCentralShare = 0.10;

  /// 相鄰的擦痕合併成一塊，距離是框框短邊除以這個數。
  static const mergeDivisor = 12;
  static const maxSkinShiftDeltaE = 12.0;
  static const minRingPixels = 50;
  static const minPartRatio = 0.10;

  /// SAM 與 ΔE 的重疊低於這個值時，請使用者特別確認。
  static const minMethodAgreement = 0.40;

  // ARCore 深度面積
  static const depthRingRatio = 0.75;
  static const minDepthPoints = 20;
  static const maxDepthResidual = 0.03;

  // 組織分類（跟健康皮膚比較的相對值）
  static const maskInset = 2;
  static const darkValueRatio = 0.45;
  static const paleMaxSaturation = 0.15;
  static const paleMinValue = 0.12;
  static const yellowHueShift = 10.0;
  static const redSaturationGain = 0.15;
  static const maxExcludedRatioWound = 0.30;
}
