import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../imaging/pixel_mask.dart';
import '../services/sam_segmenter.dart';
import 'box_select_screen.dart';
import 'mask_edit_screen.dart';

/// 框選後用 SAM 切出範圍，再讓使用者確認。中途返回時是 null。
/// [onSegmented] 會收到自動切割花費的時間。
Future<PixelMask?> outlineOnPhoto(
  BuildContext context,
  SamSegmenter sam,
  Uint8List photo,
  int width,
  int height, {
  void Function(Duration elapsed)? onSegmented,
}) async {
  final navigator = Navigator.of(context);
  final box = await navigator.push<PixelRect>(MaterialPageRoute(
      builder: (_) =>
          BoxSelectScreen(photo: photo, width: width, height: height)));
  if (box == null) return null;

  SamImage? image;
  PixelMask? automatic;
  try {
    // SAM 執行失敗時改由使用者自己塗。
    try {
      final watch = Stopwatch()..start();
      image = await sam.encode(photo, width, height);
      final mask = await image.segment(box);
      onSegmented?.call(watch.elapsed);
      if (mask.count > 0) automatic = mask;
    } catch (_) {}
    if (!navigator.mounted) return null;
    final found = automatic, encoded = image;
    final edited = await navigator.push<MaskEditResult>(MaterialPageRoute(
      builder: (_) => MaskEditScreen(
        photo: photo,
        automatic: found ?? PixelMask(width, height),
        notice: found == null ? '自動找不到邊界，請用筆刷塗出範圍。' : null,
        refine: found == null || encoded == null
            ? null
            : (points) => encoded.segment(box, points),
      ),
    ));
    return edited?.mask;
  } finally {
    await image?.dispose();
  }
}
