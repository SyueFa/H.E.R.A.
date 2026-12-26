import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/imaging/tissue_analysis.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/services/report_service.dart';
import 'package:image/image.dart' as img;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('報告分頁正確，照片遺失也能產生', () async {
    final folder = Directory.systemTemp.createTempSync('hera_report_');
    addTearDown(() => folder.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => folder.path,
    );
    final photo = img.Image(width: 600, height: 800);
    img.fill(photo, color: img.ColorRgb8(205, 150, 125));
    img.fillCircle(photo,
        x: 300, y: 400, radius: 110, color: img.ColorRgb8(160, 40, 40));
    final path = '${folder.path}/a.jpg';
    File(path).writeAsBytesSync(img.encodeJpg(photo));

    final wound = WoundCase(
      id: 'c', label: '左膝擦傷', createdAt: DateTime(2026, 3),
      injuredOn: DateTime(2026, 3), type: WoundType.abrasion,
    );
    final records = [
      for (var i = 0; i < 8; i++)
        Assessment(
          id: '$i', caseId: 'c',
          measurement: Measurement(
            capturedAt: DateTime(2026, 3, i + 1, 9, 5),
            area: AreaEstimate(
                method: AreaMethod.distance, pixels: 1000,
                cm2: 6 - i * 0.6, reliable: false),
            tissue: {TissueClass.red: 1 - i / 8, TissueClass.pink: i / 8},
            depthCm2: i.isEven ? 5.5 : null,
          ),
          symptoms: i == 0 ? WarningSymptom.values.toSet() : const {},
          caveats: Caveat.values.toSet(),
          status: HealingStatus.values[i % 3],
          reasons: const ['面積縮小 12%', '顏色往粉紅色新生皮膚變化'],
          photoPath: i == 7 ? '${folder.path}/missing.jpg' : path,
        ),
    ];

    // 設定 REPORT_PREVIEW 與 REPORT_FONT 可以輸出頁面，用眼睛檢查排版。
    final preview = Platform.environment['REPORT_PREVIEW'];
    final font = Platform.environment['REPORT_FONT'];
    if (font != null) {
      await (FontLoader('preview')
            ..addFont(File(font).readAsBytes().then(ByteData.sublistView)))
          .load();
    }
    final service = ReportService(fontFamily: font == null ? null : 'preview');
    final pages = await service.renderPages(wound, records, DateTime(2026, 3, 9));
    expect(pages, hasLength(3));
    for (final (i, page) in pages.indexed) {
      final image = img.decodeJpg(page)!;
      expect((image.width, image.height), (1240, 1754));
      if (preview != null) File('$preview/page$i.jpg').writeAsBytesSync(page);
    }

    final pdf = File(await service.create(wound, records));
    expect(String.fromCharCodes(pdf.readAsBytesSync().take(5)), '%PDF-');
    await ReportService.clear();
    expect(pdf.existsSync(), false);
  });
}
