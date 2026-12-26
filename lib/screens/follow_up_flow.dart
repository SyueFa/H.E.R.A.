import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../imaging/depth_area.dart';
import '../imaging/imaging_params.dart';
import '../imaging/pixel_mask.dart';
import '../imaging/torch_capture.dart';
import '../models/assessment.dart';
import '../models/questionnaire.dart';
import '../services/assessment_store.dart';
import '../services/depth_scanner.dart';
import '../services/healing_assessor.dart';
import '../services/photo_storage_service.dart';
import '../services/reminder_service.dart';
import '../services/sam_segmenter.dart';
import '../services/user_settings_service.dart';
import '../services/wound_detector.dart';
import '../services/wound_pipeline.dart';
import 'box_select_screen.dart';
import 'camera_setup_screen.dart';
import 'capture_screen.dart';
import 'case_form_screen.dart';
import 'depth_scan_screen.dart';
import 'mask_edit_screen.dart';
import 'result_screen.dart';
import 'symptom_screen.dart';
import 'visit_reminder_tile.dart';

/// 依序帶使用者走完建檔與追蹤的每個畫面。任何一步按返回都會中止，
/// 不會留下不完整的紀錄。
class FollowUpFlow {
  final AssessmentStore store;
  final WoundDetector detector;
  final SamSegmenter sam;
  final ReminderService reminders;
  static const _pipeline = WoundPipeline();
  static const _hint = '鏡頭距離約 20 公分、正對拍攝。補光燈會自動開關，請拿穩不要動。';

  const FollowUpFlow({
    required this.store,
    required this.detector,
    required this.sam,
    required this.reminders,
  });

  Future<T?> _push<T>(BuildContext context, Widget screen) =>
      Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));

  /// 新增檔案，或補齊舊檔案缺少的資料與基準照。
  Future<WoundCase?> prepare(BuildContext context, [WoundCase? existing]) async {
    WoundCase? current = existing;
    if (current?.injuredOn == null || current?.type == null) {
      current = await _push<WoundCase>(
          context, CaseFormScreen(store: store, existing: existing));
    }
    if (current == null) return null;
    if (await CameraSetupScreen.isNeeded()) {
      if (!context.mounted) return null;
      final done = await _push<bool>(context, CameraSetupScreen(store: store));
      if (done != true) return null;
    }
    if (current.baselineSkin != null) return current;
    final flatField = await store.getFlatField();
    if (!context.mounted) return null;
    return _captureBaseline(context, current, flatField);
  }

  Future<WoundCase?> _captureBaseline(
    BuildContext context,
    WoundCase base,
    Float32List? flatField, {
    String notice = '',
  }) {
    return _push<WoundCase>(
      context,
      CaptureScreen<WoundCase>(
        title: '拍健康皮膚',
        hint: '$notice把框對準傷口旁邊的健康皮膚，避開毛髮和痣。\n$_hint',
        showCenterFrame: true,
        flatField: flatField,
        skippable: const {RetakeReason.notSkin, RetakeReason.skinUneven},
        onCaptured: (capture, {required force}) async {
          final skin = await _pipeline.baselineSkin(capture, force: force);
          final updated =
              base.copyWith(
            baselineSkin: skin,
            baselineColorId: capture.colorId,
            baselineCamera: capture.settings,
            baselineForced: force,
          );
          await store.saveCase(updated);
          return updated;
        },
      ),
    );
  }

  Future<void> run(BuildContext context, WoundCase selected) async {
    var wound = await prepare(context, selected);
    if (wound == null || !wound.isReady) return;
    final flatField = await store.getFlatField();
    final history = await store.getAssessments(wound.id);
    if (!context.mounted) return;

    final capture = await _push<ProcessedCapture>(
      context,
      CaptureScreen<ProcessedCapture>(
        title: '拍攝：${wound.label}',
        hint: _hint,
        flatField: flatField,
        settings: wound.baselineCamera,
        onCaptured: (capture, {required force}) async => capture,
      ),
    );
    if (capture == null || !context.mounted) return;
    if (capture.colorId != wound.baselineColorId) {
      wound = await _captureBaseline(context, wound, flatField,
          notice: '相機設定改變了，請重拍一次健康皮膚。\n');
      if (wound == null || !context.mounted) return;
    }

    try {
      final assessment = await _analyze(context, wound, capture, history);
      if (assessment == null || !context.mounted) return;
      final canScan = await UserSettingsService().getAdvancedCamera() &&
          await DepthScanner.isSupported();
      if (!context.mounted) return;
      await _push<void>(
        context,
        ResultScreen(
          assessment: assessment,
          visitReminder: VisitReminderTile(
              caseId: wound.id, store: store, reminders: reminders),
          onScan: canScan
              ? (context, latest) => _scan(context, wound!, latest, history)
              : null,
        ),
      );
    } on RetakeException catch (e) {
      if (context.mounted) _notify(context, e.reason.message);
    } catch (e) {
      if (context.mounted) _notify(context, '分析失敗，這次沒有儲存：$e');
    }
  }

  /// 另外用 AR 拍一張有深度的照片量實際面積，並重新判定燈號。
  Future<Assessment?> _scan(BuildContext context, WoundCase wound,
      Assessment assessment, List<Assessment> history) async {
    final shot = await _push<DepthPhoto>(context, const DepthScanScreen());
    if (shot == null || !context.mounted) return null;
    SamImage? image;
    try {
      final box = await _push<PixelRect>(
        context,
        BoxSelectScreen(
            photo: shot.photo, width: shot.width, height: shot.height),
      );
      if (box == null || !context.mounted) return null;
      image = await _encode(shot.photo, shot.width, shot.height);
      final automatic = await _segmentBySam(image, box);
      if (!context.mounted) return null;
      final edited = await _push<MaskEditResult>(
        context,
        MaskEditScreen(
          photo: shot.photo,
          automatic: automatic ?? PixelMask(shot.width, shot.height),
          notice: automatic == null ? '自動找不到傷口邊界，請用筆刷塗出傷口範圍。' : null,
          refine: automatic == null
              ? null
              : (points) => image!.segment(box, points),
        ),
      );
      if (edited == null) return null;
      final area =
          await compute((a) => measureDepthArea(a.$1, a.$2), (shot, edited.mask));
      final measurement = assessment.measurement.withDepth(area.cm2);
      final verdict = HealingAssessor().assess(
        current: measurement,
        history: [for (final a in history) a.measurement],
        injuredOn: wound.injuredOn!,
        symptoms: assessment.symptoms,
        surroundingSkinChanged:
            assessment.caveats.contains(Caveat.surroundingSkinChanged),
      );
      final updated = assessment.copyWith(
        measurement: measurement,
        caveats: {
          ...assessment.caveats.where((c) => c != Caveat.noRealArea),
          Caveat.experimentalDepth,
        },
        status: verdict.status,
        reasons: verdict.reasons,
      );
      await store.saveAssessment(updated);
      // 留下品質數據，之後用來評估準確度。
      await PhotoStorageService().save(
        '${assessment.id}_depth.json',
        utf8.encode(jsonEncode({
          'cm2': area.cm2,
          'distance_cm': area.distanceCm,
          'residual': area.residual,
          'points': area.points,
        })),
      );
      return updated;
    } on RetakeException catch (e) {
      if (context.mounted) _notify(context, e.reason.message);
    } catch (e) {
      if (context.mounted) _notify(context, 'AR 量測失敗：$e');
    } finally {
      await image?.dispose();
    }
    return null;
  }

  Future<Assessment?> _analyze(
    BuildContext context,
    WoundCase wound,
    ProcessedCapture capture,
    List<Assessment> history,
  ) async {
    // 使用者畫框的時候就先編碼照片，之後比較不用等。
    final encoding = _encode(capture.photo, capture.width, capture.height);
    try {
      return await _analyzeWith(context, wound, capture, history, encoding);
    } finally {
      await (await encoding)?.dispose();
    }
  }

  Future<Assessment?> _analyzeWith(
    BuildContext context,
    WoundCase wound,
    ProcessedCapture capture,
    List<Assessment> history,
    Future<SamImage?> encoding,
  ) async {
    final detected = await _detect(capture);
    if (!context.mounted) return null;
    final box = await _push<PixelRect>(
      context,
      BoxSelectScreen(
        photo: capture.photo,
        width: capture.width,
        height: capture.height,
        detected: detected,
      ),
    );
    if (box == null || !context.mounted) return null;

    PixelMask? byColor;
    try {
      byColor = await _pipeline.segment(capture, box, wound.baselineSkin!);
    } on RetakeException catch (e) {
      if (e.reason != RetakeReason.noWound) rethrow;
    }
    final samImage = await encoding;
    final bySam = await _segmentBySam(samImage, box);
    String? notice;
    if (bySam == null && byColor == null) {
      notice = '自動找不到傷口邊界，請用筆刷塗出傷口範圍。';
    } else if (bySam != null &&
        (byColor == null ||
            bySam.iou(byColor) < ImagingParams.minMethodAgreement)) {
      notice = '兩種判斷方法的結果差很多，請特別確認藍色範圍對不對。';
    }
    // 都找不到就給空白範圍讓使用者塗，不能把整個框當成傷口。
    final automatic =
        bySam ?? byColor ?? PixelMask(capture.width, capture.height);
    final previous = await _previousMask(history, capture);
    if (!context.mounted) return null;
    final edited = await _push<MaskEditResult>(
      context,
      MaskEditScreen(
        photo: capture.photo,
        automatic: automatic,
        previous: previous,
        notice: notice,
        alternative: bySam == null ? null : byColor,
        refine: bySam == null
            ? null
            : (points) => samImage!.segment(box, points),
      ),
    );
    if (edited == null) return null;
    final mask = edited.mask;
    final measured =
        await _pipeline.measure(capture, box, wound.baselineSkin!, mask);
    if (!context.mounted) return null;

    final symptoms =
        await _push<Set<WarningSymptom>>(context, const SymptomScreen());
    if (symptoms == null) return null;

    final now = DateTime.now();
    final measurement = Measurement(
        capturedAt: now, area: measured.area, tissue: measured.tissue);
    final verdict = HealingAssessor().assess(
      current: measurement,
      history: [for (final a in history) a.measurement],
      injuredOn: wound.injuredOn!,
      symptoms: symptoms,
      surroundingSkinChanged: measured.skinChanged,
    );
    final id = now.microsecondsSinceEpoch.toString();
    final photos = PhotoStorageService();
    // 自動結果與修正紀錄留在手機上，之後用來調整門檻。
    if (bySam != null) await photos.save('${id}_sam.png', encodeMask(bySam));
    if (byColor != null) {
      await photos.save('${id}_color.png', encodeMask(byColor));
    }
    await photos.save(
      '${id}_prompt.json',
      utf8.encode(jsonEncode({
        'box': [box.left, box.top, box.right, box.bottom],
        'points': [
          for (final p in edited.points) [p.x, p.y, p.isWound ? 1 : 0],
        ],
      })),
    );
    await photos.save('${id}_capture.json',
        utf8.encode(jsonEncode(capture.record)));
    final assessment = Assessment(
      id: id,
      caseId: wound.id,
      measurement: measurement,
      symptoms: symptoms,
      caveats: {
        if (!capture.raw) Caveat.approximateColor,
        if (!capture.result.flatFieldApplied) Caveat.noFlatField,
        if (wound.baselineForced) Caveat.forcedBaseline,
        if (measured.area.cm2 == null)
          Caveat.noRealArea
        else if (!measured.area.reliable)
          Caveat.uncalibratedDistance,
        if (measured.skinChanged) Caveat.surroundingSkinChanged,
      },
      status: verdict.status,
      reasons: verdict.reasons,
      photoPath: await photos.save('$id.jpg', capture.photo),
      maskPath: await photos.save('${id}_mask.png', encodeMask(mask)),
    );
    await store.saveAssessment(assessment);
    return assessment;
  }

  /// 自動偵測只是輔助，失敗就讓使用者自己畫框。
  Future<List<PixelRect>> _detect(ProcessedCapture c) async {
    try {
      return await detector.detect(c.photo, c.width, c.height);
    } catch (_) {
      return const [];
    }
  }

  /// SAM 載入或執行失敗時退回只用 ΔE，不中斷流程。
  Future<SamImage?> _encode(Uint8List photo, int width, int height) async {
    try {
      return await sam.encode(photo, width, height);
    } catch (_) {
      return null;
    }
  }

  Future<PixelMask?> _segmentBySam(SamImage? image, PixelRect box) async {
    try {
      final mask = await image?.segment(box);
      return mask == null || mask.count == 0 ? null : mask;
    } catch (_) {
      return null;
    }
  }

  Future<PixelMask?> _previousMask(
      List<Assessment> history, ProcessedCapture capture) async {
    final path = history.lastOrNull?.maskPath;
    if (path == null) return null;
    try {
      final mask = decodeMask(await File(path).readAsBytes());
      final sameSize =
          mask?.width == capture.width && mask?.height == capture.height;
      return sameSize ? mask : null;
    } on FileSystemException catch (_) {
      return null;
    }
  }

  void _notify(BuildContext context, String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
}
