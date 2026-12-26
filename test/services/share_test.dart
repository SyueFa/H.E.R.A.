import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart' show Canvas, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/area_estimation.dart';
import 'package:hera/models/assessment.dart';
import 'package:hera/models/healing_status.dart';
import 'package:hera/models/questionnaire.dart';
import 'package:hera/screens/share_screen.dart';
import 'package:hera/services/share_server.dart';
import 'package:hera/services/share_summary.dart';

void main() {
  final wound = WoundCase(
    id: 'c', label: '左膝擦傷', createdAt: DateTime(2026),
    injuredOn: DateTime(2026, 3, 1), type: WoundType.abrasion,
  );
  Assessment record(int i) => Assessment(
        id: '$i', caseId: 'c',
        measurement: Measurement(
          capturedAt: DateTime(2026, 3, 1).add(Duration(days: i)),
          area: const AreaEstimate(
              method: AreaMethod.distance, pixels: 1, cm2: 2.34, reliable: true),
          tissue: const {},
        ),
        symptoms: i == 0 ? WarningSymptom.values.toSet() : const {},
        caveats: const {},
        status: HealingStatus.good,
        reasons: const [],
        photoPath: '',
      );

  test('摘要由新到舊，放不下時省略舊的並說明', () {
    final few = ShareSummary.build(wound, [record(0), record(1)]);
    expect(few, contains('左膝擦傷'));
    expect(few.indexOf('2026/3/2'), lessThan(few.lastIndexOf('2026/3/1 ')));
    expect(few, contains('有膿'));
    expect(few, isNot(contains('較早')));

    final many =
        ShareSummary.build(wound, [for (var i = 0; i < 60; i++) record(i)]);
    expect(utf8.encode(many).length, lessThanOrEqualTo(ShareSummary.maxBytes));
    expect(many, contains('2026/4/29'));
    final shown = RegExp('cm²').allMatches(many).length;
    expect(many, contains('另有較早的 ${60 - shown} 筆'));

    // 沒有紀錄或名稱很長時也不會出錯。
    ShareSummary.build(wound.copyWith(label: '很長' * 200), const []);
  });

  test('只挑 Wi-Fi 或熱點的內部位址', () {
    expect(
        ShareServer.pickAddress([
          ('rmnet0', '10.1.2.3'), ('tun0', '10.8.0.2'), ('wlan0', '192.168.1.5'),
        ]),
        '192.168.1.5');
    expect(ShareServer.pickAddress([('rmnet0', '10.1.2.3')]), isNull);
    expect(ShareServer.pickAddress([('wlan0', '8.8.8.8')]), isNull);
  });

  group('分享伺服器', () {
    late File file;
    setUp(() {
      file = File('${Directory.systemTemp.createTempSync('hera_share_').path}/a')
        ..writeAsStringSync('%PDF-測試');
    });

    Future<(int, String)> get(String url, {String method = 'GET'}) =>
        HttpOverrides.runZoned(() async {
          final client = HttpClient();
          final response =
              await (await client.openUrl(method, Uri.parse(url))).close();
          final body = await utf8.decodeStream(response);
          client.close();
          return (response.statusCode, body);
        }, createHttpClient: (c) => _RealOverrides().createHttpClient(c));

    test('網址正確才拿得到，關閉後就連不上', () async {
      var notified = 0;
      final done = Completer<void>();
      final server = (await ShareServer.start(file,
          host: '127.0.0.1', onDownload: () {
        notified++;
        done.complete();
      }))!;
      expect(await get(server.url), (200, '%PDF-測試'));
      await done.future.timeout(const Duration(seconds: 2));
      expect((server.downloads, notified), (1, 1));
      final root = Uri.parse(server.url).replace(path: '/').toString();
      expect((await get(root)).$1, 404);
      expect((await get('$root../a')).$1, 404);
      expect((await get(server.url, method: 'POST')).$1, 404);
      expect(server.downloads, 1);
      await server.close();
      await server.closed;
      expect(get(server.url), throwsA(isA<SocketException>()));
    });

    test('猜錯太多次或時間到會自動關閉', () async {
      final guessed = (await ShareServer.start(file, host: '127.0.0.1'))!;
      for (var i = 0; i < 20; i++) {
        await get('${guessed.url}x').catchError((_) => (0, ''));
      }
      await guessed.closed.timeout(const Duration(seconds: 2));

      final short = (await ShareServer.start(file,
          host: '127.0.0.1', lifetime: const Duration(milliseconds: 50)))!;
      await short.closed.timeout(const Duration(seconds: 2));
    });
  });

  // 設定 QR_PREVIEW 時輸出圖片，用其他解碼程式確認掃得到。
  test('輸出 QR Code 圖片', () async {
    final text =
        ShareSummary.build(wound, [for (var i = 0; i < 60; i++) record(i)]);
    final recorder = ui.PictureRecorder();
    QrPainter(text).paint(Canvas(recorder), const Size(1000, 1000));
    final image = await recorder.endRecording().toImage(1000, 1000);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final path = Platform.environment['QR_PREVIEW']!;
    File(path).writeAsBytesSync(png!.buffer.asUint8List());
    File('$path.txt').writeAsStringSync(text);
  }, skip: Platform.environment['QR_PREVIEW'] == null);
}

class _RealOverrides extends HttpOverrides {}
