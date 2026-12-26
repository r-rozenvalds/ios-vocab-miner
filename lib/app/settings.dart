// App settings and small per-episode state, stored as JSON in the app's support directory.
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class AppSettings {
  AppSettings._(this._file, this._data);
  final File _file;
  final Map<String, dynamic> _data;

  static Future<AppSettings> load({Directory? dir}) async {
    dir ??= await getApplicationSupportDirectory();
    final f = File('${dir.path}${Platform.pathSeparator}settings.json');
    Map<String, dynamic> data = {};
    if (await f.exists()) {
      try {
        data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      } catch (_) {
        // A corrupt file: keep a copy and start from defaults rather than failing to launch.
        await f.copy('${f.path}.corrupt');
      }
    }
    // One-time migration from the spike app's settings file.
    final old = File('${dir.path}${Platform.pathSeparator}spike_settings.json');
    if (!data.containsKey('torbox_key') && await old.exists()) {
      try {
        final o = jsonDecode(await old.readAsString()) as Map<String, dynamic>;
        if (o['torbox_key'] is String) data['torbox_key'] = o['torbox_key'];
        // The deck and note type typed into the spike's Anki tab.
        if (o['anki_deck'] is String && (o['anki_deck'] as String).isNotEmpty) data['anki_deck'] = o['anki_deck'];
        if (o['anki_type'] is String && (o['anki_type'] as String).isNotEmpty) data['anki_note_type'] = o['anki_type'];
      } catch (_) {}
    }
    return AppSettings._(f, data);
  }

  String get torboxKey => (_data['torbox_key'] as String?) ?? '';
  set torboxKey(String v) => _set('torbox_key', v.trim());

  String get ankiDeck => (_data['anki_deck'] as String?) ?? 'Japanese Mined Cards';
  set ankiDeck(String v) => _set('anki_deck', v);
  String get ankiNoteType => (_data['anki_note_type'] as String?) ?? 'hiyou';
  set ankiNoteType(String v) => _set('anki_note_type', v);

  String get jimakuKey => (_data['jimaku_key'] as String?) ?? '';
  set jimakuKey(String v) => _set('jimaku_key', v.trim());

  /// The Jimaku entry chosen for a torrent, so the next episodes of that show find their subtitles by themselves.
  int? jimakuEntryFor(int torrentId) => (((_data['jimaku_entries'] as Map?) ?? const {})['$torrentId'] as num?)?.toInt();
  void setJimakuEntry(int torrentId, int entryId) =>
      _set('jimaku_entries', {...((_data['jimaku_entries'] as Map?) ?? const {}), '$torrentId': entryId});

  /// The same per season of a show ("title|season"), across its torrents.
  int? jimakuSeasonEntry(String key) => (((_data['jimaku_seasons'] as Map?) ?? const {})[key] as num?)?.toInt();
  void setJimakuSeasonEntry(String key, int entryId) =>
      _set('jimaku_seasons', {...((_data['jimaku_seasons'] as Map?) ?? const {}), key: entryId});

  bool get pauseOnLookup => (_data['pause_on_lookup'] as bool?) ?? true;
  set pauseOnLookup(bool v) => _set('pause_on_lookup', v);
  double get subtitleSize => ((_data['subtitle_size'] as num?) ?? 26).toDouble();
  set subtitleSize(double v) => _set('subtitle_size', v);

  /// Where the desktop publishes known_words.json (a secret Gist's raw URL).
  String get knownWordsUrl => (_data['known_words_url'] as String?) ?? '';
  set knownWordsUrl(String v) => _set('known_words_url', v.trim());
  bool get highlightUnknown => (_data['highlight_unknown'] as bool?) ?? true;
  set highlightUnknown(bool v) => _set('highlight_unknown', v);

  /// Streaming over mobile data: 'ask' (with the file size), 'allow' or 'never'.
  String get streamOnCellular => (_data['stream_on_cellular'] as String?) ?? 'ask';
  set streamOnCellular(String v) => _set('stream_on_cellular', v);
  /// Downloads use mobile data too (otherwise they wait for Wi-Fi).
  bool get downloadOnCellular => (_data['download_on_cellular'] as bool?) ?? false;
  set downloadOnCellular(bool v) => _set('download_on_cellular', v);
  /// Delete a downloaded episode once it's been watched to the end.
  bool get deleteWatched => (_data['delete_watched'] as bool?) ?? false;
  set deleteWatched(bool v) => _set('delete_watched', v);

  /// Torrent search (Nyaa): the last category and the trusted-uploaders filter.
  String get nyaaCategory => (_data['nyaa_category'] as String?) ?? '1_0';
  set nyaaCategory(String v) => _set('nyaa_category', v);
  bool get nyaaTrusted => (_data['nyaa_trusted'] as bool?) ?? false;
  set nyaaTrusted(bool v) => _set('nyaa_trusted', v);

  /// Torrent search results by season and episode instead of one flat list.
  bool get searchGrouped => (_data['search_grouped'] as bool?) ?? true;
  set searchGrouped(bool v) => _set('search_grouped', v);

  /// Words mined on the phone (dictionary forms), shown as "mined" until a snapshot includes them.
  List<String> get minedWords => ((_data['mined_words'] as List?) ?? const []).cast<String>();
  set minedWords(List<String> v) => _set('mined_words', v.length > 3000 ? v.sublist(v.length - 3000) : v);

  /// Small app state that doesn't need its own accessor (e.g. which covers were looked up).
  Object? raw(String key) => _data[key];
  void setRaw(String key, Object value) => _set(key, value);

  /// Per-episode state, keyed by [episodeKey]: position (ms), subtitle delay (ms), chosen subtitle source.
  Map<String, dynamic> episode(String key) =>
      Map<String, dynamic>.from(((_data['episodes'] as Map?) ?? const {})[key] as Map? ?? const {});

  void setEpisode(String key, Map<String, dynamic> value) {
    final eps = Map<String, dynamic>.from((_data['episodes'] as Map?) ?? const {});
    eps[key] = {...value, 'updated': DateTime.now().millisecondsSinceEpoch};
    // Keep the 200 most recent episodes.
    if (eps.length > 200) {
      final keys = eps.keys.toList()
        ..sort((a, b) => ((eps[a] as Map)['updated'] as int? ?? 0).compareTo((eps[b] as Map)['updated'] as int? ?? 0));
      for (final k in keys.take(eps.length - 200)) {
        eps.remove(k);
      }
    }
    _set('episodes', eps);
  }

  void _set(String k, Object v) {
    _data[k] = v;
    _save();
  }

  Future<void>? _pending;
  void _save() {
    // Coalesce bursts of changes into one write; write to a temp file and rename so a crash can't truncate it.
    _pending ??= Future.delayed(const Duration(milliseconds: 300), () async {
      _pending = null;
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_data));
      await tmp.rename(_file.path);
    });
  }

  Future<void> flush() async {
    final p = _pending;
    if (p != null) await p;
  }
}

String episodeKey(int torrentId, int fileId) => 'tb:$torrentId:$fileId';
