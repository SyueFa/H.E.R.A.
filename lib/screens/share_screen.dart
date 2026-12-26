import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:qr/qr.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../services/report_service.dart';
import '../services/share_server.dart';
import '../services/share_summary.dart';

/// 用 QR Code 給醫師或家人看紀錄。資料不經過雲端。
class ShareScreen extends StatefulWidget {
  final WoundCase wound;

  /// 由舊到新。
  final List<Assessment> records;
  const ShareScreen({super.key, required this.wound, required this.records});

  @override
  State<ShareScreen> createState() => _ShareScreenState();
}

class _ShareScreenState extends State<ShareScreen> with WidgetsBindingObserver {
  late final _summary = ShareSummary.build(widget.wound, widget.records);
  ShareServer? _server;
  bool _starting = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _server?.close().ignore();
    ReportService.clear().ignore();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _server?.close().ignore();
  }

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _message = null;
    });
    String? message;
    try {
      final path =
          await const ReportService().create(widget.wound, widget.records);
      final server = await ShareServer.start(File(path), onDownload: () {
        if (mounted) setState(() {});
      });
      if (server == null) {
        message = '手機沒有連上 Wi-Fi，也沒有開熱點，對方無法連線。';
      } else if (!mounted) {
        await server.close();
      } else {
        _server = server;
        server.closed.then((_) {
          if (mounted) {
            setState(() {
              _server = null;
              _message = '分享已經結束，需要時可以重新開始。';
            });
          }
        }).ignore();
      }
    } catch (e) {
      message = '無法開始分享：$e';
    }
    if (mounted) {
      setState(() {
        _starting = false;
        _message = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('QR Code 分享'),
            bottom: const TabBar(
                tabs: [Tab(text: '文字摘要'), Tab(text: '含照片報告')]),
          ),
          body: TabBarView(children: [_summaryTab(), _reportTab()]),
        ),
      );

  Widget _summaryTab() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('請對方用手機相機掃描。不需要網路，也不含照片。',
              textAlign: TextAlign.center),
          const SizedBox(height: 16),
          QrView(data: _summary),
          const SizedBox(height: 16),
          Text(_summary,
              style: const TextStyle(color: AppTheme.inkSoft, height: 1.6)),
          const SizedBox(height: 12),
          const Text('掃描的人會得到以上內容，請只給你信任的人掃描。',
              style: TextStyle(fontSize: 12, color: AppTheme.inkSoft)),
        ],
      );

  Widget _reportTab() {
    final server = _server;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          '對方要跟這支手機連到同一個 Wi-Fi，或連上這支手機的熱點。'
          '報告直接從這支手機傳過去，不經過雲端。',
          style: TextStyle(height: 1.6),
        ),
        const SizedBox(height: 8),
        const Text('傳輸過程沒有加密，請不要在公共 Wi-Fi 使用，可以改開手機熱點。',
            style: TextStyle(color: AppTheme.bad)),
        const SizedBox(height: 16),
        if (server == null)
          FilledButton(
            onPressed: _starting ? null : _start,
            child: Text(_starting ? '準備中…' : '開始分享'),
          )
        else ...[
          QrView(data: server.url),
          const SizedBox(height: 12),
          SelectableText(server.url,
              textAlign: TextAlign.center, style: AppTheme.mono(fontSize: 16)),
          const SizedBox(height: 12),
          Text(
            server.downloads == 0
                ? '等待對方開啟。離開這個畫面或 ${ShareServer.lifetime.inMinutes} 分鐘後會自動結束。'
                : '對方已開啟 ${server.downloads} 次。',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          OutlinedButton(
              onPressed: () => server.close(), child: const Text('結束分享')),
        ],
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_message!, textAlign: TextAlign.center),
          ),
      ],
    );
  }
}

/// 畫出 QR Code，四周保留白邊才掃得到。
class QrView extends StatelessWidget {
  final String data;
  const QrView({super.key, required this.data});

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: AspectRatio(
            aspectRatio: 1,
            child: CustomPaint(painter: QrPainter(data)),
          ),
        ),
      );
}

class QrPainter extends CustomPainter {
  static const _quiet = 4;
  final String data;
  final QrImage _image;

  QrPainter(this.data)
      : _image = QrImage(QrCode.fromData(
            data: data, errorCorrectLevel: QrErrorCorrectLevel.L));

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final count = _image.moduleCount;
    final cell = size.shortestSide / (count + 2 * _quiet);
    // 邊緣不要模糊，相鄰的格子之間才不會出現白線。
    final black = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < count; row++) {
      for (var column = 0; column < count; column++) {
        if (!_image.isDark(row, column)) continue;
        canvas.drawRect(
            Rect.fromLTWH(
                (column + _quiet) * cell, (row + _quiet) * cell, cell, cell),
            black);
      }
    }
  }

  @override
  bool shouldRepaint(QrPainter old) => old.data != data;
}
