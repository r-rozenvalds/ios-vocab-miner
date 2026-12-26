// Jimaku (https://jimaku.cc): community Japanese subtitle files for anime. Free API key from jimaku.cc → Account.
// API: https://jimaku.cc/api/docs (OpenAPI at /api/openapi.json). The key goes in the Authorization header as is.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../core/subtitles/episodes.dart';
import '../spike/log.dart';

const _api = 'https://jimaku.cc/api';
final _subExt = RegExp(r'\.(ass|ssa|srt|vtt)$', caseSensitive: false);
final _archiveExt = RegExp(r'\.zip$', caseSensitive: false);

class JimakuEntry {
  JimakuEntry(this.id, this.name, this.englishName, this.japaneseName, {this.anilistId});
  final int id;
  final String name; // romaji usually
  final String? englishName, japaneseName;
  final int? anilistId;

  String get display => englishName != null && englishName!.isNotEmpty && englishName != name ? '$name · $englishName' : name;
}

class JimakuFile {
  JimakuFile(this.url, this.name, this.size);
  final String url, name;
  final int size;
  bool get isSubtitle => _subExt.hasMatch(name);
  bool get isArchive => _archiveExt.hasMatch(name);
}

class JimakuException implements Exception {
  JimakuException(this.message);
  final String message;
  @override
  String toString() => message;
}

class JimakuClient {
  JimakuClient(this.apiKey, {http.Client? client}) : _http = client ?? http.Client();
  final String apiKey;
  final http.Client _http;

  Map<String, String> get _headers => {'Authorization': apiKey};

  Future<dynamic> _get(String path, Map<String, String> query) async {
    final r = await _http.get(Uri.parse('$_api$path').replace(queryParameters: query.isEmpty ? null : query), headers: _headers);
    if (r.statusCode == 401) throw JimakuException('Jimaku rejected the API key.');
    if (r.statusCode == 429) throw JimakuException('Jimaku: too many requests, try again in a minute.');
    if (r.statusCode != 200) throw JimakuException('Jimaku HTTP ${r.statusCode}');
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<List<JimakuEntry>> search(String query) async =>
      parseEntries(await _get('/entries/search', {'query': query, 'anime': 'true'}) as List);

  Future<List<JimakuFile>> files(int entryId, {int? episode}) async {
    final list = await _get('/entries/$entryId/files', {if (episode != null) 'episode': '$episode'}) as List;
    return [
      for (final f in list.cast<Map<String, dynamic>>())
        JimakuFile(f['url'] as String, f['name'] as String, ((f['size'] ?? 0) as num).toInt()),
    ];
  }

  /// Downloads a file, from the on-disk cache when we've fetched it before.
  Future<Uint8List> download(JimakuFile f) async {
    final cache = File('${(await getApplicationSupportDirectory()).path}/jimaku/${cacheName(f.url)}');
    if (await cache.exists()) return cache.readAsBytes();
    final r = await _http.get(Uri.parse(f.url), headers: _headers);
    if (r.statusCode != 200) throw JimakuException('Jimaku download failed: HTTP ${r.statusCode}');
    try {
      await cache.parent.create(recursive: true);
      await cache.writeAsBytes(r.bodyBytes, flush: true);
    } catch (e) {
      log('jimaku: not cached: $e'); // the subtitles still work, only not offline
    }
    return r.bodyBytes;
  }
}

/// The cache file name for a URL. File names are limited to 255 bytes, and a Japanese character takes 9 in an encoded
/// URL, so long ones keep only their end plus a hash of the whole URL.
String cacheName(String url) {
  final safe = url.replaceAll(RegExp(r'^https?://'), '').replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  if (safe.length <= 200) return safe;
  var h = 0xcbf29ce484222325; // FNV-1a, 64 bits
  for (final b in utf8.encode(url)) {
    h = (h ^ b) * 0x100000001b3;
  }
  final hex = (h >>> 32).toRadixString(16).padLeft(8, '0') + (h & 0xffffffff).toRadixString(16).padLeft(8, '0');
  return '${hex}_${safe.substring(safe.length - 100)}';
}

List<JimakuEntry> parseEntries(List list) => [
      for (final e in list.cast<Map<String, dynamic>>())
        JimakuEntry(
          (e['id'] as num).toInt(),
          (e['name'] ?? '') as String,
          e['english_name'] as String?,
          e['japanese_name'] as String?,
          anilistId: (e['anilist_id'] as num?)?.toInt(),
        ),
    ];

/// The subtitle files inside a zip, as (name, bytes).
List<(String, Uint8List)> subtitlesInZip(Uint8List bytes) {
  final arc = ZipDecoder().decodeBytes(bytes);
  return [
    for (final f in arc.files)
      if (f.isFile && _subExt.hasMatch(f.name) && !f.name.contains('__MACOSX')) (f.name, f.content),
  ];
}

/// Orders subtitle files for an episode: matching episode number first (other episodes dropped), then files from
/// the same kind of release as [videoName] (same group, BD vs WEB — the timing usually matches), then Japanese-
/// looking names, then .srt over .ass (Jimaku .ass files often mix in signs and songs), then by name.
List<T> rankForEpisode<T>(List<T> items, String Function(T) name, int? episode, {String videoName = ''}) {
  final video = releaseTokens(videoName);
  int score(T t) {
    final b = name(t).split('/').last;
    final lower = b.toLowerCase();
    var s = 0;
    if (episode != null) {
      final ep = episodeNumber(b);
      if (ep == episode) {
        s -= 100;
      } else if (ep != null) {
        return 1000; // another episode
      }
    }
    s -= 8 * releaseTokens(b).intersection(video).length;
    if (RegExp(r'lyrics|signs|songs|op ?& ?ed', caseSensitive: false).hasMatch(b)) s += 30;
    if (RegExp(r'(^|[^a-z])(ja|jp|jpn|japanese)([^a-z]|$)').hasMatch(lower)) s -= 3;
    if (lower.contains('eng')) s += 3;
    if (lower.endsWith('.srt')) s -= 2;
    return s;
  }

  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i], score(items[i]))];
  indexed.sort((a, b) {
    final c = a.$3.compareTo(b.$3);
    return c != 0 ? c : name(a.$2).compareTo(name(b.$2));
  });
  return [for (final x in indexed) if (x.$3 < 1000) x.$2];
}

const _sourceWords = {
  'bd': 'bd', 'bdrip': 'bd', 'bluray': 'bd', 'blu-ray': 'bd', 'bdremux': 'bd',
  'web': 'web', 'webrip': 'web', 'web-dl': 'web', 'webdl': 'web', 'nf': 'web', 'netflix': 'web', 'cr': 'web',
  'amzn': 'web', 'hdtv': 'tv', 'tv': 'tv', 'at-x': 'tv',
};

/// What identifies a release in a file name: the [Group] tag and the source (bd / web / tv).
Set<String> releaseTokens(String fileName) {
  final out = <String>{};
  final group = RegExp(r'^\[([^\]]+)\]').firstMatch(fileName.trim());
  if (group != null) out.add('group:${group.group(1)!.toLowerCase()}');
  for (final w in fileName.toLowerCase().split(RegExp(r'[\s\[\]().,_+]+|(?<=\w)\.(?=\w)'))) {
    final src = _sourceWords[w];
    if (src != null) out.add('src:$src');
  }
  return out;
}
