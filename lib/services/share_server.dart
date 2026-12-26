import 'dart:async';
import 'dart:io';
import 'dart:math';

/// 在手機上暫時開一個網頁位址，讓同一個 Wi-Fi 的裝置下載報告。
///
/// 檔案直接從這支手機傳到對方，不經過任何伺服器。連線沒有加密，
/// 所以只在分享畫面開著時運作，網址含隨機碼，時間到或猜錯太多次就關閉。
class ShareServer {
  static const lifetime = Duration(minutes: 10);
  static const _maxWrong = 20;

  /// 去掉容易看錯的字，方便在電腦上手動輸入。
  static const _alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

  final HttpServer _server;
  final int _port;
  final File _file;
  final String _code;
  final String host;
  final _closed = Completer<void>();
  late final Timer _timer;
  int _wrong = 0;

  /// 對方成功下載的次數。
  int downloads = 0;
  final void Function()? onDownload;

  ShareServer._(this._server, this._file, this._code, this.host, this.onDownload,
      Duration lifetime)
      : _port = _server.port {
    _timer = Timer(lifetime, close);
    _server.listen(_handle, onError: (_) {});
  }

  late final String url = 'http://$host:$_port/$_code';

  /// 關閉時完成，不論是使用者離開、時間到或猜錯太多次。
  Future<void> get closed => _closed.future;

  /// 沒有連上 Wi-Fi 時回傳 null。
  static Future<ShareServer?> start(
    File file, {
    void Function()? onDownload,
    Duration lifetime = lifetime,
    String? host,
  }) async {
    final address = host ?? await _localAddress();
    if (address == null) return null;
    final random = Random.secure();
    final code = String.fromCharCodes([
      for (var i = 0; i < 8; i++)
        _alphabet.codeUnitAt(random.nextInt(_alphabet.length)),
    ]);
    // 只在這個區域網路位址上開放，不碰行動網路。
    final server = await HttpServer.bind(address, 0);
    return ShareServer._(server, file, code, address, onDownload, lifetime);
  }

  static Future<String?> _localAddress() async {
    final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return pickAddress([
      for (final i in all)
        for (final a in i.addresses) (i.name, a.address),
    ]);
  }

  /// 從網路介面挑出 Wi-Fi 或手機熱點的位址。
  static String? pickAddress(List<(String, String)> interfaces) {
    const wifi = ['wlan', 'swlan', 'ap', 'en0', 'bridge'];
    for (final prefix in wifi) {
      for (final (name, address) in interfaces) {
        if (name.startsWith(prefix) && _isPrivate(address)) return address;
      }
    }
    return null;
  }

  static bool _isPrivate(String address) {
    final p = address.split('.').map(int.parse).toList();
    return p[0] == 10 ||
        (p[0] == 172 && p[1] >= 16 && p[1] <= 31) ||
        (p[0] == 192 && p[1] == 168);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers
        ..set('Cache-Control', 'no-store')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Referrer-Policy', 'no-referrer');
      final allowed = request.method == 'GET' || request.method == 'HEAD';
      if (!allowed || request.uri.path != '/$_code') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        // 瀏覽器會自動要網站圖示，不算猜錯。
        if (request.uri.path != '/favicon.ico' && ++_wrong >= _maxWrong) {
          await close();
        }
        return;
      }
      response.headers
        ..contentType = ContentType('application', 'pdf')
        ..set('Content-Disposition', 'inline; filename="wound-report.pdf"')
        ..contentLength = await _file.length();
      if (request.method == 'GET') {
        await response.addStream(_file.openRead());
      }
      await response.close();
      if (request.method == 'GET') {
        downloads++;
        onDownload?.call();
      }
    } catch (_) {
      // 對方中途離開，不影響下一次連線。
    }
  }

  Future<void> close() async {
    if (_closed.isCompleted) return;
    _closed.complete();
    _timer.cancel();
    await _server.close(force: true);
  }
}
