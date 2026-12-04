// Known words on the phone: a snapshot of the desktop's Anki words (known_words.json, published to a secret Gist by
// tools/publish_known.py) plus the words mined on the phone. Drives the unknown-word colouring of the subtitles.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/dictionary/dictionary_db.dart';
import '../core/known.dart';
import '../spike/log.dart';
import 'settings.dart';

class KnownWordsService extends ChangeNotifier {
  KnownWordsService(this._dir, this._settings);
  final Directory _dir;
  final AppSettings _settings;

  KnownWords words = KnownWords();
  String updated = ''; // when the desktop published the snapshot
  String status = '';
  String? _dictPath;

  File get _cache => File('${_dir.path}/known_words.json');

  /// Whether there's a snapshot to compare with (without one every word would look unknown).
  bool get hasSnapshot => words.byTerm.isNotEmpty;

  Future<void> load() async {
    words.mined.addAll(_settings.minedWords);
    try {
      if (await _cache.exists()) _apply(await _cache.readAsString(), save: false);
    } catch (e) {
      log('known words: cached snapshot unreadable: $e');
    }
    refresh();
  }

  /// Downloads the snapshot (when a URL is set and the phone is online); the cached copy is used otherwise.
  Future<String> refresh() async {
    final url = _settings.knownWordsUrl;
    if (url.isEmpty) return status = hasSnapshot ? status : 'No known-words URL set';
    try {
      // Gist raw URLs are cached by GitHub for a few minutes; a query string gets a fresh copy.
      final uri = Uri.parse(url);
      final r = await http
          .get(uri.replace(queryParameters: {...uri.queryParameters, 't': '${DateTime.now().millisecondsSinceEpoch}'}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}');
      _apply(utf8.decode(r.bodyBytes), save: true);
    } catch (e) {
      log('known words: download failed: $e');
      status = hasSnapshot ? 'Offline: using the saved list (${words.length} words)' : 'Download failed: $e';
      notifyListeners();
    }
    return status;
  }

  void _apply(String json, {required bool save}) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final byTerm = (j['words'] as Map).cast<String, String>();
    final mined = words.mined;
    words = KnownWords(byTerm);
    // Mined words the desktop now knows about are no longer "mined".
    words.mined.addAll(mined.where((m) => !byTerm.containsKey(m)));
    if (words.mined.length != mined.length) _settings.minedWords = words.mined.toList();
    updated = (j['updated'] as String?) ?? '';
    status = '${words.length} known words${updated.isEmpty ? '' : ' · published ${updated.split('T').first}'}';
    log('known words: ${words.length} terms (published $updated)');
    if (save) _cache.writeAsString(json).catchError((Object e) => _cache);
    notifyListeners();
    _spread();
  }

  /// Called once the dictionary is open: every spelling of a known word counts as known.
  void attachDictionary(String dbPath) {
    _dictPath = dbPath;
    _spread();
  }

  /// Runs the word-id query (thousands of terms) on a separate isolate with its own read-only connection.
  Future<void> _spread() async {
    final path = _dictPath;
    if (path == null || words.byTerm.isEmpty) return;
    final target = words;
    final byTerm = Map<String, String>.from(target.byTerm);
    final sw = Stopwatch()..start();
    try {
      final byId = await Isolate.run(() {
        final db = DictionaryDB(path);
        try {
          return buildWordIds(db, byTerm);
        } finally {
          db.close();
        }
      });
      if (!identical(target, words)) return; // a newer snapshot arrived meanwhile
      target.byId = byId;
      log('known words: ${byId.length} dictionary words in ${sw.elapsedMilliseconds} ms');
      notifyListeners();
    } catch (e) {
      log('known words: word ids failed: $e');
    }
  }

  void addMined(String expression) {
    if (expression.isEmpty || words.byTerm.containsKey(expression) || !words.mined.add(expression)) return;
    _settings.minedWords = words.mined.toList();
    notifyListeners();
  }
}
