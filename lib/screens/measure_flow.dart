import 'package:flutter/material.dart';
import '../imaging/color_math.dart';
import '../imaging/imaging_params.dart';
import '../imaging/pixel_mask.dart';
import '../imaging/torch_capture.dart';
import '../services/sam_segmenter.dart';
import '../services/wound_pipeline.dart';
import 'box_select_screen.dart';
import 'mask_edit_screen.dart';

/// 依框框與提示點切出傷口，跟 [SamImage.segment] 相同。
typedef SamCut = Future<PixelMask> Function(PixelRect box,
    [List<SamPoint> points]);

/// 使用者確認過的範圍與量測結果。
typedef MeasuredWound = ({
  PixelRect box,
  MaskEditResult edited,
  PixelMask? bySam,
  PixelMask? byColor,
  WoundMeasurement measured,
});

/// 框選、確認邊界、量測。使用者按返回時是 null。
///
/// 框框或範圍造成的問題會回到對應的畫面，保留已經畫好的內容；
/// 需要新照片時丟出 [RetakeException]，由呼叫端重新拍攝。
Future<MeasuredWound?> measureWound(
  BuildContext context, {
  required ProcessedCapture capture,
  required Rgb baselineSkin,
  required Future<SamCut?> sam,
  List<PixelRect> detected = const [],
  PixelMask? previous,
  WoundPipeline pipeline = const WoundPipeline(),
}) async {
  Future<T?> push<T>(Widget screen) =>
      Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));

  PixelRect? box;
  while (true) {
    box = await push<PixelRect>(BoxSelectScreen(
      photo: capture.photo,
      width: capture.width,
      height: capture.height,
      detected: detected,
      initial: box,
    ));
    if (box == null) return null;
    final selected = box;

    final SegmentResult found;
    try {
      found = await pipeline.segment(capture, selected, baselineSkin);
    } on RetakeException catch (e) {
      if (e.reason != RetakeReason.noSkinAround) rethrow;
      if (!context.mounted) return null;
      switch (await _askRetake(context, e.reason, back: '重新框選')) {
        case _Choice.back:
          continue;
        case _Choice.retake:
          rethrow;
        case _:
          return null;
      }
    }
    var skinConfirmed = false;
    if (found.skinChanged) {
      if (!context.mounted) return null;
      switch (await _askSkinChanged(context, back: '重新框選')) {
        case _Choice.back:
          continue;
        case _Choice.proceed:
          skinConfirmed = true;
        case _Choice.retake:
          throw const RetakeException(RetakeReason.skinChanged);
        case null:
          return null;
      }
    }

    // 以跟健康皮膚的色差為主，SAM 當檢查。
    final byColor = found.mask;
    final cut = await sam;
    PixelMask? bySam;
    try {
      final mask = await cut?.call(selected);
      if (mask != null && mask.count > 0) bySam = mask;
    } catch (_) {
      // SAM 只用來檢查與點選修正，執行失敗也能繼續。
    }
    String? notice;
    if (bySam == null && byColor == null) {
      notice = '自動找不到傷口邊界，請用筆刷塗出傷口範圍。';
    } else if (bySam != null &&
        (byColor == null ||
            bySam.iou(byColor) < ImagingParams.minMethodAgreement)) {
      notice = '兩種判斷方法的結果差很多，請特別確認藍色範圍對不對。';
    }

    MaskEditResult? edited;
    while (true) {
      if (!context.mounted) return null;
      edited = await push<MaskEditResult>(MaskEditScreen(
        photo: capture.photo,
        // 都找不到就給空白範圍讓使用者塗，不能把整個框當成傷口。
        automatic:
            byColor ?? bySam ?? PixelMask(capture.width, capture.height),
        initial: edited,
        previous: previous,
        notice: notice,
        alternative: byColor == null ? null : bySam,
        refine: bySam == null ? null : (points) => cut!(selected, points),
      ));
      if (edited == null) return null;

      try {
        final measured = await pipeline.measure(
            capture, selected, baselineSkin, edited.mask);
        // 避開確認過的傷口後，周圍膚色可能跟框選時算的不同。
        if (measured.skinChanged && !skinConfirmed) {
          if (!context.mounted) return null;
          switch (await _askSkinChanged(context, back: '調整範圍')) {
            case _Choice.back:
              continue;
            case _Choice.proceed:
              break;
            case _Choice.retake:
              throw const RetakeException(RetakeReason.skinChanged);
            case null:
              return null;
          }
        }
        return (
          box: selected,
          edited: edited,
          bySam: bySam,
          byColor: byColor,
          measured: measured,
        );
      } on RetakeException catch (e) {
        if (e.reason != RetakeReason.noSkinAround &&
            e.reason != RetakeReason.woundGlare) {
          rethrow;
        }
        if (!context.mounted) return null;
        switch (await _askRetake(context, e.reason, back: '調整範圍')) {
          case _Choice.back:
            continue;
          case _Choice.retake:
            rethrow;
          case _:
            return null;
        }
      }
    }
  }
}

enum _Choice { back, retake, proceed }

Future<_Choice?> _askRetake(BuildContext context, RetakeReason reason,
        {required String back}) =>
    _ask(
      context,
      title: '這張照片不能用',
      message: '${reason.message}。\n\n如果是範圍畫錯，可以先$back；範圍沒有錯就請重拍。',
      back: back,
    );

Future<_Choice?> _askSkinChanged(BuildContext context,
        {required String back}) =>
    _ask(
      context,
      title: '周圍皮膚的顏色變了',
      message: '傷口周圍的顏色跟健康皮膚照差很多。\n\n'
          '• 框到傷口、衣物或藥水：$back\n'
          '• 有陰影或反光：重拍\n'
          '• 皮膚真的變紅或變色：直接繼續，結果會特別註明',
      back: back,
      proceed: '皮膚真的變色，繼續',
    );

/// 一定要選一個，避免誤觸旁邊就放棄這次紀錄。按系統返回鍵時是 null。
Future<_Choice?> _ask(
  BuildContext context, {
  required String title,
  required String message,
  required String back,
  String? proceed,
}) =>
    showDialog<_Choice>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        Widget button(String label, _Choice choice) => TextButton(
              onPressed: () => Navigator.pop(context, choice),
              child: Text(label),
            );
        return AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(message)),
          actions: [
            button(back, _Choice.back),
            button('重拍', _Choice.retake),
            if (proceed != null) button(proceed, _Choice.proceed),
          ],
        );
      },
    );
