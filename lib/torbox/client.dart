// TorBox API client (https://api-docs.torbox.app). Works on every paid plan: mylist, requestdl, createtorrent
// and checkcached.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

const _base = 'https://api.torbox.app/v1/api';

final _videoExt = RegExp(r'\.(mkv|mp4|m4v|webm|avi|mov)$', caseSensitive: false);
final _subExt = RegExp(r'\.(ass|ssa|srt|vtt)$', caseSensitive: false);

class TorboxFile {
  TorboxFile(this.id, this.path, this.name, this.size, this.mimetype);
  final int id;
  final String path; // path inside the torrent, e.g. "Show S01/Show - 01.mkv"
  final String name; // file name only
  final int size;
  final String mimetype;

  bool get isVideo => mimetype.startsWith('video/') || _videoExt.hasMatch(name);
  bool get isSubtitle => _subExt.hasMatch(name);
}

class TorboxTorrent {
  TorboxTorrent(this.id, this.name, this.size, this.state, this.files, {this.updatedAt});
  final int id;
  final String name;
  final int size;
  final String state;
  final List<TorboxFile> files; // empty until the download has finished
  final DateTime? updatedAt;

  bool get ready => files.isNotEmpty;
}

class TorboxClient {
  TorboxClient(this.apiKey, {http.Client? client, this.cacheDir}) : _http = client ?? http.Client();
  final String apiKey;
  final http.Client _http;

  /// Keeps the last library list and the downloaded subtitle files, for offline use.
  final Directory? cacheDir;

  /// When the last [myList] came from the saved copy (no connection).
  DateTime? offlineSince;

  File? get _listCache => cacheDir == null ? null : File('${cacheDir!.path}/mylist.json');

  Future<List<TorboxTorrent>> myList({bool bypassCache = false}) async {
    final uri = Uri.parse('$_base/torrents/mylist?bypass_cache=$bypassCache');
    final http.Response r;
    try {
      r = await _http.get(uri, headers: {'Authorization': 'Bearer $apiKey'}).timeout(const Duration(seconds: 20));
    } catch (e) {
      // No connection: the saved list (downloaded episodes still play).
      final f = _listCache;
      if (f != null && await f.exists()) {
        offlineSince = await f.lastModified();
        return parseMyList(await f.readAsString());
      }
      rethrow;
    }
    if (r.statusCode == 401 || r.statusCode == 403) throw TorboxException('TorBox rejected the API key (HTTP ${r.statusCode}).');
    if (r.statusCode != 200) {
      throw TorboxException('TorBox HTTP ${r.statusCode}: ${r.body.length > 300 ? r.body.substring(0, 300) : r.body}');
    }
    final body = utf8.decode(r.bodyBytes);
    final list = parseMyList(body);
    offlineSince = null;
    final f = _listCache;
    if (f != null) {
      try {
        await f.parent.create(recursive: true);
        await f.writeAsString(body);
      } catch (_) {}
    }
    return list;
  }

  /// Permalink: every request redirects to a fresh CDN link, so it never expires mid-episode.
  /// append_name puts the file name in the URL, so mpv sees the extension.
  String permalink(int torrentId, int fileId) =>
      '$_base/torrents/requestdl?token=${Uri.encodeQueryComponent(apiKey)}'
      '&torrent_id=$torrentId&file_id=$fileId&redirect=true&append_name=true';

  /// Downloads a (small) file, e.g. a subtitle file from the torrent; kept on disk, so it works offline next time.
  Future<Uint8List> download(int torrentId, int fileId) async {
    final cache = cacheDir == null ? null : File('${cacheDir!.path}/files/${torrentId}_$fileId');
    if (cache != null && await cache.exists()) return cache.readAsBytes();
    final r = await _http.get(Uri.parse(permalink(torrentId, fileId)));
    if (r.statusCode != 200) throw TorboxException('Download failed: HTTP ${r.statusCode}');
    if (cache != null) {
      try {
        await cache.parent.create(recursive: true);
        await cache.writeAsBytes(r.bodyBytes, flush: true);
      } catch (_) {}
    }
    return r.bodyBytes;
  }

  /// Adds a torrent from a magnet link (createtorrent). Returns TorBox's torrent id. A cached torrent is ready at
  /// once; otherwise TorBox downloads it first and it shows up in [myList] when finished.
  Future<int?> addMagnet(String magnet, {String? name}) async {
    final req = http.MultipartRequest('POST', Uri.parse('$_base/torrents/createtorrent'))
      ..headers['Authorization'] = 'Bearer $apiKey'
      ..fields['magnet'] = magnet;
    if (name != null && name.isNotEmpty) req.fields['name'] = name;
    final r = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 30)));
    Map<String, dynamic>? body;
    try {
      body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {}
    if (r.statusCode == 401) throw TorboxException('TorBox rejected the API key (HTTP 401).');
    if (r.statusCode != 200 || body?['success'] != true) {
      final why = body?['detail'] ?? body?['error'] ?? (r.body.length > 200 ? r.body.substring(0, 200) : r.body);
      throw TorboxException('TorBox couldn\'t add it (HTTP ${r.statusCode}): $why');
    }
    final data = body!['data'];
    return data is Map ? (data['torrent_id'] as num?)?.toInt() : null;
  }

  /// The info hashes (lower-case) among [hashes] that TorBox has cached. At most 100 per request.
  Future<Set<String>> checkCached(List<String> hashes) async {
    final out = <String>{};
    for (var i = 0; i < hashes.length; i += 100) {
      final chunk = hashes.sublist(i, i + 100 > hashes.length ? hashes.length : i + 100);
      final uri = Uri.parse('$_base/torrents/checkcached?format=list&hash=${chunk.join(',')}');
      final r = await _http.get(uri, headers: {'Authorization': 'Bearer $apiKey'}).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw TorboxException('TorBox checkcached HTTP ${r.statusCode}');
      out.addAll(parseCached(utf8.decode(r.bodyBytes)));
    }
    return out;
  }

  /// Follows the permalink once and reports whether the CDN honours HTTP range requests.
  Future<String> checkRange(String url) async {
    final req = http.Request('GET', Uri.parse(url))
      ..headers['Range'] = 'bytes=1000000-1000099'
      ..followRedirects = true;
    final sw = Stopwatch()..start();
    final resp = await _http.send(req);
    var n = 0;
    await for (final chunk in resp.stream) {
      n += chunk.length;
      if (n > 4096) break;
    }
    return 'HTTP ${resp.statusCode}, content-range=${resp.headers['content-range']}, '
        'accept-ranges=${resp.headers['accept-ranges']}, read $n B in ${sw.elapsedMilliseconds} ms';
  }
}

class TorboxException implements Exception {
  TorboxException(this.message);
  final String message;
  @override
  String toString() => message;
}

List<TorboxTorrent> parseMyList(String json) {
  final body = jsonDecode(json) as Map<String, dynamic>;
  if (body['success'] != true) throw TorboxException('TorBox: ${body['detail'] ?? body['error']}');
  final data = (body['data'] as List?) ?? const [];
  return [
    for (final t in data.cast<Map<String, dynamic>>())
      TorboxTorrent(
        (t['id'] as num).toInt(),
        (t['name'] ?? '') as String,
        ((t['size'] ?? 0) as num).toInt(),
        (t['download_state'] ?? '') as String,
        [
          for (final f in ((t['files'] as List?) ?? const []).cast<Map<String, dynamic>>())
            TorboxFile(
              (f['id'] as num).toInt(),
              ((f['name'] ?? f['short_name'] ?? '') as String),
              ((f['short_name'] ?? _baseName(f['name'] as String? ?? '')) as String),
              ((f['size'] ?? 0) as num).toInt(),
              (f['mimetype'] ?? '') as String,
            ),
        ],
        updatedAt: DateTime.tryParse((t['updated_at'] ?? t['created_at'] ?? '') as String),
      ),
  ];
}

/// checkcached's answer → the cached hashes. `data` is a list of {hash, …} (format=list) or a map keyed by hash
/// (format=object); uncached hashes are left out, and with none cached `data` may be null or empty.
Set<String> parseCached(String json) {
  final body = jsonDecode(json);
  final data = body is Map ? body['data'] : null;
  if (data is Map) return {for (final k in data.keys) '$k'.toLowerCase()};
  if (data is List) {
    return {
      for (final e in data)
        if (e is Map && e['hash'] is String) (e['hash'] as String).toLowerCase() else if (e is String) e.toLowerCase(),
    };
  }
  return {};
}

String _baseName(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

String fmtSize(int bytes) {
  if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
  if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}
