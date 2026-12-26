import 'dart:math';

/// 面積的計算方式。只有同一種方式的紀錄可以互相比較。
enum AreaMethod { pixels, distance, depth }

/// 相機的幾何資料，由手機回報。
class CameraGeometry {
  final double focalLengthMm;
  final double sensorLongSideMm;
  final double distanceCm;

  /// 手機宣稱對焦距離有校正過。沒校正的距離誤差可能很大。
  final bool distanceCalibrated;

  const CameraGeometry({
    required this.focalLengthMm,
    required this.sensorLongSideMm,
    required this.distanceCm,
    required this.distanceCalibrated,
  });

  bool get isValid =>
      focalLengthMm > 0 &&
      sensorLongSideMm > 0 &&
      distanceCm.isFinite &&
      distanceCm > focalLengthMm / 10;
}

class AreaEstimate {
  final AreaMethod method;
  final int pixels;

  /// 沒有距離資料時是 null，不能拿像素數假裝成 cm²。
  final double? cm2;
  final bool reliable;

  const AreaEstimate({
    required this.method,
    required this.pixels,
    required this.cm2,
    required this.reliable,
  });
}

/// 假設傷口平面且正對鏡頭。[imageLongSide] 是遮罩所在影像的長邊像素數，
/// 而且影像長邊必須涵蓋整個感光元件長邊（沒有數位變焦）。
AreaEstimate estimateArea({
  required int maskPixels,
  required int imageLongSide,
  CameraGeometry? geometry,
}) {
  if (geometry == null || !geometry.isValid) {
    return AreaEstimate(
      method: AreaMethod.pixels,
      pixels: maskPixels,
      cm2: null,
      reliable: false,
    );
  }
  // 薄透鏡：近距離拍攝時像距比焦距長，要用（物距 − 焦距）計算。
  final f = geometry.focalLengthMm / 10;
  final edgeCm = geometry.sensorLongSideMm /
      10 /
      imageLongSide *
      (geometry.distanceCm - f) /
      f;
  return AreaEstimate(
    method: AreaMethod.distance,
    pixels: maskPixels,
    cm2: maskPixels * pow(edgeCm, 2).toDouble(),
    reliable: geometry.distanceCalibrated,
  );
}
