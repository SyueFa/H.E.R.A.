import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../imaging/area_estimation.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../screens/result_screen.dart' show formatArea, tissueLabels;

/// 把一個傷口的所有紀錄整理成 PDF，全部在手機上完成。
///
/// 每一頁先用 Flutter 畫成圖片再放進 PDF，這樣可以直接用手機內建的中文字型，
/// 不必在 App 裡多放一份字型檔。代價是 PDF 裡的文字不能選取。
class ReportService {
  /// 測試時可以換字型。正式使用時是手機的系統字型。
  final String? fontFamily;
  const ReportService({this.fontFamily});

  // A4，每英吋 150 點。
  static const pageWidth = 1240.0, pageHeight = 1754.0;
  static const _margin = 80.0, _contentWidth = pageWidth - 2 * _margin;
  static const _blockHeight = 360.0, _photoSide = 320.0;
  static const _bottom = pageHeight - 110;

  static Future<Directory> _folder() async =>
      Directory(p.join((await getTemporaryDirectory()).path, 'reports'));

  /// 刪掉之前產生的報告，不在暫存區留下傷口照片。
  static Future<void> clear() async {
    final folder = await _folder();
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  /// 清空後的分享暫存資料夾。
  static Future<Directory> emptyFolder() async {
    await clear();
    final folder = await _folder();
    await folder.create(recursive: true);
    return folder;
  }

  /// 產生 PDF，回傳檔案路徑。
  Future<String> create(WoundCase wound, List<Assessment> records) async {
    final pages = await renderPages(wound, records, DateTime.now());
    final bytes = await Isolate.run(() => _toPdf(pages));
    final folder = await emptyFolder();
    final file = File(p.join(folder.path, '傷口紀錄.pdf'));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  static Future<Uint8List> _toPdf(List<Uint8List> pages) {
    final document = pw.Document();
    for (final page in pages) {
      document.addPage(pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(pw.MemoryImage(page), fit: pw.BoxFit.fill),
      ));
    }
    return document.save();
  }

  /// 每一頁的 JPEG。[records] 由舊到新，報告裡最新的排在最前面。
  Future<List<Uint8List>> renderPages(
      WoundCase wound, List<Assessment> records, DateTime now) async {
    final pages = <Uint8List>[];
    var recorder = ui.PictureRecorder();
    var canvas = _newPage(recorder);

    Future<void> finish() async {
      _text(canvas, '第 ${pages.length + 1} 頁　由 H.E.R.A. App 產生，僅供參考，不是醫療診斷。',
          const Offset(_margin, pageHeight - 80), _contentWidth,
          size: 20, color: AppTheme.inkSoft);
      pages.add(await _encode(recorder.endRecording()));
    }

    var y = _header(canvas, wound, records, now);
    for (final record in records.reversed) {
      if (y + _blockHeight > _bottom) {
        await finish();
        recorder = ui.PictureRecorder();
        canvas = _newPage(recorder);
        y = _margin;
      }
      await _block(canvas, record, y);
      y += _blockHeight;
    }
    await finish();
    return pages;
  }

  Canvas _newPage(ui.PictureRecorder recorder) => Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, pageWidth, pageHeight),
        Paint()..color = Colors.white);

  double _header(Canvas canvas, WoundCase wound, List<Assessment> records,
      DateTime now) {
    var y = _margin;
    y += _text(canvas, '傷口紀錄：${wound.label}', Offset(_margin, y), _contentWidth,
        size: 44, bold: true, maxLines: 2);
    y += 16;
    final injured = wound.injuredOn;
    y += _text(
      canvas,
      [
        if (wound.type != null) '類型：${wound.type!.label}',
        if (injured != null) '受傷日期：${_date(injured)}',
        '紀錄次數：${records.length}',
        '產生日期：${_date(now)}',
      ].join('　'),
      Offset(_margin, y),
      _contentWidth,
      size: 24,
      color: AppTheme.inkSoft,
    );
    y += 30;
    if (records.length >= 2) {
      _chart(canvas, records, Rect.fromLTWH(_margin, y, _contentWidth, 300));
      y += 330;
    }
    return y;
  }

  /// 面積變化圖。不同計算方式不能畫在一起，只畫最近使用的那一種。
  void _chart(Canvas canvas, List<Assessment> records, Rect area) {
    final all = [for (final r in records) r.measurement];
    final method = all.last.trendMethod(all.sublist(0, all.length - 1));
    final points = [
      for (final m in all)
        if (m.areaBy(method) != null) m,
    ];
    if (points.isEmpty) return;
    final real = method != AreaMethod.pixels;
    final values = [
      for (final m in points)
        real ? m.areaBy(method)! : m.area.pixels / points.first.area.pixels * 100,
    ];
    _text(canvas, real ? '面積變化（cm²）' : '面積變化（第一次＝100%）', area.topLeft,
        area.width,
        size: 24, bold: true);
    final plot = Rect.fromLTRB(
        area.left + 90, area.top + 50, area.right - 40, area.bottom - 45);
    final top = values.reduce(max) * 1.1;
    if (!(top > 0)) return;
    final grid = Paint()
      ..color = AppTheme.line
      ..strokeWidth = 2;
    for (final f in [0.0, 0.5, 1.0]) {
      final y = plot.bottom - plot.height * f;
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
      _text(canvas, (top * f).toStringAsFixed(real ? 1 : 0),
          Offset(area.left, y - 14), 80,
          size: 20, color: AppTheme.inkSoft, align: TextAlign.right);
    }
    Offset at(int i) => Offset(
          points.length == 1
              ? plot.center.dx
              : plot.left + plot.width * i / (points.length - 1),
          plot.bottom - plot.height * values[i] / top,
        );
    final line = Paint()
      ..color = AppTheme.blue
      ..strokeWidth = 4;
    final step = (points.length / 8).ceil();
    for (var i = 0; i < points.length; i++) {
      if (i > 0) canvas.drawLine(at(i - 1), at(i), line);
      canvas.drawCircle(at(i), 7, line);
      if (i % step == 0) {
        final d = points[i].capturedAt;
        _text(canvas, '${d.month}/${d.day}',
            Offset(at(i).dx - 50, plot.bottom + 12), 100,
            size: 20, color: AppTheme.inkSoft, align: TextAlign.center);
      }
    }
  }

  Future<void> _block(Canvas canvas, Assessment a, double y) async {
    canvas.drawLine(
        Offset(_margin, y),
        Offset(pageWidth - _margin, y),
        Paint()
          ..color = AppTheme.line
          ..strokeWidth = 2);
    y += 20;
    final frame = Rect.fromLTWH(_margin, y, _photoSide, _photoSide);
    await _photo(canvas, a.photoPath, frame);

    final x = frame.right + 30, width = pageWidth - _margin - x;
    final style = StatusStyle.of(a.status);
    final pill = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, 170, 44), const Radius.circular(22));
    canvas.drawRRect(pill, Paint()..color = style.bg);
    _text(canvas, style.label, Offset(x, y + 6), 170,
        size: 24, bold: true, color: style.color, align: TextAlign.center);
    final at = a.measurement.capturedAt;
    String two(int v) => '$v'.padLeft(2, '0');
    _text(canvas, '${_date(at)} ${two(at.hour)}:${two(at.minute)}',
        Offset(x + 190, y + 6), width - 190,
        size: 24, color: AppTheme.inkSoft);
    y += 60;
    final lines = [
      '面積：${formatArea(a.measurement)}',
      '表面顏色：${[
        for (final e in tissueLabels.entries)
          if ((a.measurement.ratio(e.key) * 100).round() > 0)
            '${e.value.$1} ${(a.measurement.ratio(e.key) * 100).round()}%',
      ].join('、')}',
      '判定原因：${a.reasons.join('、')}',
      '症狀：${a.symptoms.isEmpty ? '沒有勾選警訊' : a.symptoms.map((s) => s.label).join('、')}',
      if (a.caveats.isNotEmpty)
        '限制：${a.caveats.map((c) => c.message).join('；')}',
    ];
    for (final (i, line) in lines.indexed) {
      final left = frame.bottom - y;
      if (left < 28) break;
      final last = i == lines.length - 1;
      y += _text(canvas, line, Offset(x, y), width,
              size: last && i == 4 ? 20 : 23,
              color: i == 4 ? AppTheme.inkSoft : AppTheme.ink,
              maxLines: min(i == 3 ? 4 : 2, left ~/ 28)) +
          6;
    }
  }

  Future<void> _photo(Canvas canvas, String path, Rect frame) async {
    ui.Image image;
    try {
      final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
          targetWidth: 640);
      image = (await codec.getNextFrame()).image;
      codec.dispose();
    } catch (_) {
      canvas.drawRect(frame, Paint()..color = AppTheme.bg);
      _text(canvas, '照片無法讀取', frame.centerLeft - const Offset(0, 14),
          frame.width,
          size: 22, color: AppTheme.inkSoft, align: TextAlign.center);
      return;
    }
    final fitted = applyBoxFit(
        BoxFit.contain,
        Size(image.width.toDouble(), image.height.toDouble()),
        frame.size);
    canvas.drawImageRect(
      image,
      Offset.zero & fitted.source,
      Alignment.center.inscribe(fitted.destination, frame),
      Paint()..filterQuality = FilterQuality.medium,
    );
    image.dispose();
  }

  /// 畫文字並回傳高度。
  double _text(
    Canvas canvas,
    String text,
    Offset at,
    double width, {
    required double size,
    bool bold = false,
    Color color = AppTheme.ink,
    TextAlign align = TextAlign.left,
    int maxLines = 1,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: size,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          color: color,
        ),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(minWidth: width, maxWidth: width);
    painter.paint(canvas, at);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  Future<Uint8List> _encode(ui.Picture picture) async {
    final image =
        await picture.toImage(pageWidth.toInt(), pageHeight.toInt());
    picture.dispose();
    final raw = (await image.toByteData())!;
    image.dispose();
    return Isolate.run(() => img.encodeJpg(
          img.Image.fromBytes(
              width: pageWidth.toInt(),
              height: pageHeight.toInt(),
              bytes: raw.buffer,
              numChannels: 4),
          quality: 88,
        ));
  }

  static String _date(DateTime d) => '${d.year}/${d.month}/${d.day}';
}
