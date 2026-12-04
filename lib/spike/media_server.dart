import 'dart:io';
import 'dart:typed_data';

import 'log.dart';

/// Serves card media to AnkiMobile at `http://127.0.0.1:PORT/m/NAME`.
/// Every request is logged with a timestamp, so the log shows whether AnkiMobile fetched the files
/// while Kagayaku was in the background (spike S2).
class MediaServer {
  MediaServer._(this._server);
  final HttpServer _server;
  final Map<String, (Uint8List, String)> _files = {};

  /// Names that have been downloaded (GET) at least once.
  final Set<String> served = {};

  int get port => _server.port;
  String url(String name) => 'http://127.0.0.1:$port/m/$name';

  static Future<MediaServer> start({int port = 8787}) async {
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    final ms = MediaServer._(server);
    server.listen(ms._handle, onError: (e) => log('media server error: $e'));
    log('media server listening on 127.0.0.1:${server.port}');
    return ms;
  }

  void put(String name, Uint8List bytes, String contentType) => _files[name] = (bytes, contentType);

  void _handle(HttpRequest req) {
    final name = req.uri.pathSegments.length == 2 && req.uri.pathSegments[0] == 'm' ? req.uri.pathSegments[1] : null;
    final f = name == null ? null : _files[name];
    log('media server: ${req.method} ${req.uri.path} from ${req.headers.value('user-agent') ?? '?'} '
        '-> ${f == null ? 404 : 200}');
    if (f == null) {
      req.response.statusCode = HttpStatus.notFound;
    } else {
      req.response.headers.contentType = ContentType.parse(f.$2);
      req.response.contentLength = f.$1.length;
      if (req.method != 'HEAD') {
        req.response.add(f.$1);
        served.add(name!);
      }
    }
    req.response.close();
  }
}
