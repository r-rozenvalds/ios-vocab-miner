// Pictures for the library: show covers from AniList (looked up by the show's name, or by the Jimaku entry's
// AniList id when known), and frames the player saves while you watch (for "Continue watching" and episode rows).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../spike/log.dart';
import 'library.dart';
import 'settings.dart';

class LibraryArt extends ChangeNotifier {
  LibraryArt(this._support, this._settings);
  final Directory _support;
  final AppSettings _settings;

  Directory get _covers => Directory('${_support.path}/covers');
  Directory get _thumbs => Directory('${_support.path}/thumbs');

  // ------------------------------------------------------------------ frames

  File thumbFile(Episode e) => File('${_thumbs.path}/${e.torrent.id}_${e.file.id}.jpg');

  File? thumb(Episode e) {
    final f = thumbFile(e);
    return f.existsSync() ? f : null;
  }

  Future<void> saveThumb(Episode e, Uint8List jpg) async {
    final f = thumbFile(e);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(jpg, flush: true);
    await FileImage(f).evict(); // the library shows the new frame, not the cached old one
    notifyListeners();
  }

  // ------------------------------------------------------------------ covers

  final Map<int, Future<File?>> _pending = {};
  Future<void> _queue = Future.value();

  File _coverFile(int torrentId) => File('${_covers.path}/$torrentId.jpg');

  /// The show's cover, from disk or (once) from AniList. Null when there's none.
  Future<File?> cover(Show s, {int? anilistId}) {
    final f = _coverFile(s.torrent.id);
    if (f.existsSync()) return Future.value(f);
    final tried = ((_settings.raw('cover_tried') as Map?) ?? const {})['${s.torrent.id}'];
    if (tried == true) return Future.value(null);
    // One AniList request at a time, spaced out (its limit is 90 a minute).
    return _pending.putIfAbsent(s.torrent.id, () {
      final job = _queue.then((_) => _fetch(s, anilistId, f));
      _queue = job.then((_) => Future.delayed(const Duration(milliseconds: 800)), onError: (_) {});
      return job;
    });
  }

  Future<File?> _fetch(Show s, int? anilistId, File out) async {
    try {
      const query = r'query($id: Int, $q: String) { Media(id: $id, search: $q, type: ANIME) { coverImage { large } } }';
      final r = await http
          .post(Uri.parse('https://graphql.anilist.co'),
              headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
              body: jsonEncode({
                'query': query,
                'variables': {if (anilistId != null) 'id': anilistId else 'q': s.title},
              }))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 429) return null; // rate limited: try again next time
      final url = ((((jsonDecode(r.body) as Map)['data'] as Map?)?['Media'] as Map?)?['coverImage'] as Map?)?['large'];
      if (url is! String) {
        _markTried(s.torrent.id);
        return null;
      }
      final img = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
      if (img.statusCode != 200) return null;
      await out.parent.create(recursive: true);
      await out.writeAsBytes(img.bodyBytes, flush: true);
      notifyListeners();
      return out;
    } catch (e) {
      log('cover ${s.title}: $e');
      return null;
    } finally {
      _pending.remove(s.torrent.id);
    }
  }

  void _markTried(int torrentId) {
    final m = Map<String, dynamic>.from((_settings.raw('cover_tried') as Map?) ?? const {});
    m['$torrentId'] = true;
    _settings.setRaw('cover_tried', m);
  }
}
