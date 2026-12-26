// The player: TorBox stream via mpv, the app's own Japanese subtitle line (tap a word to look it up), line
// navigation, subtitle/audio track choice, subtitle delay and resume.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' hide SubtitleView;
import 'package:path_provider/path_provider.dart';

import '../anki/card_queue.dart';
import '../anki/media.dart';
import '../app/analysis.dart';
import '../app/background.dart';
import '../app/library.dart';
import '../app/services.dart';
import '../app/settings.dart';
import '../core/anki/template.dart';
import '../core/dictionary/translator.dart';
import '../core/subtitles/episodes.dart';
import '../core/subtitles/model.dart';
import '../core/subtitles/parser.dart';
import '../core/subtitles/tokenizer.dart';
import '../spike/log.dart';
import '../subs/jimaku.dart';
import '../torbox/client.dart';
import 'anki_queue.dart';
import 'downloads_ui.dart';
import 'jimaku_sheet.dart';
import 'lookup_panel.dart';
import 'subtitle_view.dart';
import 'transcript_panel.dart';

/// Where the Japanese line comes from: a whole subtitle file (from the torrent or Jimaku: line navigation, later
/// the transcript), an embedded track decoded by mpv (current line only), or nothing.
sealed class SubSource {
  const SubSource();
  String get key;
}

class TrackSub extends SubSource {
  const TrackSub(this.key, this.label, this.track);
  @override
  final String key; // file:<torbox file id> or jimaku:<entry id>:<file name>
  final String label;
  final SubTrack track;
}

class EmbeddedSub extends SubSource {
  const EmbeddedSub(this.trackId);
  final String trackId; // mpv sid
  @override
  String get key => 'emb:$trackId';
}

class NoSub extends SubSource {
  const NoSub();
  @override
  String get key => 'none';
}

const _jaCodes = {'ja', 'jpn', 'jp', 'japanese'};

/// Bumped when the last open player closes, so the episode list can refresh its progress bars (switching episodes
/// replaces the player route, which completes the list's push future early).
final playerClosed = ValueNotifier<int>(0);
int _openPlayers = 0;

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.episode,
    this.showTitle = '',
    this.episodes = const [],
    this.index = -1,
    this.startMs,
  });
  final Episode episode;
  final int? startMs; // open at this moment (from the mining history) instead of the saved position
  final String showTitle;
  final List<Episode> episodes; // the show's episodes, for previous/next
  final int index; // of [episode] in [episodes]
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  final _services = AppServices.instance;
  late final Player _player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
  late final VideoController _video = VideoController(_player);
  NativePlayer get _native => _player.platform as NativePlayer;
  final List<StreamSubscription> _subs = [];
  late final String _key = episodeKey(widget.episode.torrent.id, widget.episode.file.id);

  Duration _pos = Duration.zero, _dur = Duration.zero;
  bool _playing = false, _buffering = true;
  List<String> _embeddedText = const [];
  SubSource _source = const NoSub();
  final Map<String, TrackSub> _tracks = {}; // whole subtitle files loaded so far, by key
  final Map<String, JimakuFile> _jimakuFile = {}; // to reload a Jimaku track next time
  int _embeddedDelay = 0; // ms, for mpv's sub-delay
  bool _resumed = false;
  Timer? _saveTimer, _hideTimer;
  bool _controls = true;
  String _subStatus = 'Looking for Japanese subtitles…';
  bool _needJapanese = false; // nothing Japanese found: offer Jimaku
  bool _userChose = false; // remember the source only when the user picked it

  // Lookup state
  List<LookupResult>? _results;
  TextRange? _highlight;
  String _lookupText = '';
  int _lookupIndex = 0;
  int? _lookupStartMs, _lookupEndMs; // the looked-up line's time in the video, for the sentence clip
  String _lookupTranslation = '';
  bool _pausedByLookup = false;
  final Set<String> _added = {}; // entries queued for Anki from the current line

  double? _dragMs; // the slider while it's being dragged
  String? _toastMsg; // shown at the top, never over the subtitle line
  Timer? _toastTimer;

  // Words of each line (for the unknown-word colours), tokenized a few lines ahead, one line per timer tick.
  final Map<String, List<Token>> _tokens = {};
  final Set<String> _tokenQueue = {};
  bool _tokenizing = false;
  String _shownText = '';
  String _mediaUrl = ''; // the local file of a downloaded episode, else the TorBox permalink
  int _hwdecRetries = 0;
  bool _wasBackground = false;
  Timer? _hwdecTimer;
  Timer? _thumbTimer, _firstThumb, _homeBarTimer;

  // Phase 5: analysis (coverage, i+1), transcript, OP/ED skip.
  TrackAnalysis? _analysis;
  String? _analyzedKey;
  bool _transcript = false;
  List<(int, int)> _chapterSongs = []; // from OP/ED chapters, video ms
  List<(int, int)>? _lineSongs; // from lyric lines, when there are no such chapters
  String? _lineSongsKey;

  Episode? get _prevEp => widget.index > 0 ? widget.episodes[widget.index - 1] : null;
  Episode? get _nextEp =>
      widget.index >= 0 && widget.index + 1 < widget.episodes.length ? widget.episodes[widget.index + 1] : null;

  /// The last ~2 minutes (ED, preview) or the end: offer the next episode.
  bool get _nearEnd => _nextEp != null && _dur > Duration.zero && _dur - _pos < const Duration(seconds: 120);

  /// What the screen shows that depends on the position. mpv reports the position every frame; rebuilding the whole
  /// player (and laying out the subtitle) 24+ times a second only to draw the same thing kept the phone busy and hot.
  String get _visibleState {
    final src = _source;
    final line = src is TrackSub ? (src.track.lineAt(_pos.inMilliseconds)?.index ?? -1) : -1;
    return '$line|${_controls ? _pos.inSeconds : -1}|$_nearEnd|${_songNow?.$1}';
  }

  List<(int, int)> get _songRegions {
    if (_chapterSongs.isNotEmpty) return _chapterSongs;
    final src = _source;
    if (src is! TrackSub) return const [];
    if (_lineSongsKey != src.key) {
      _lineSongsKey = src.key;
      _lineSongs = songRunsFromLines(src.track);
    }
    return _lineSongs ?? const [];
  }

  /// The OP/ED being played now (not in its last 2 s), if any.
  (int, int)? get _songNow {
    final ms = _pos.inMilliseconds;
    for (final r in _songRegions) {
      if (ms >= r.$1 && ms < r.$2 - 2000) return r;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _openPlayers++;
    WidgetsBinding.instance.addObserver(this);
    _services.known.addListener(_onKnownChanged);
    _services.dictionary.addListener(_onDictionary);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _hideHomeBar();
    _subs.addAll([
      _player.stream.position.listen((p) {
        if (!mounted) return;
        final before = _visibleState;
        _pos = p;
        if (_visibleState != before) {
          _tokenizeAhead();
          setState(() {});
        }
      }),
      _player.stream.duration.listen((d) {
        if (mounted) setState(() => _dur = d);
        _maybeResume();
      }),
      _player.stream.playing.listen((p) {
        if (mounted) setState(() => _playing = p);
      }),
      _player.stream.buffering.listen((b) {
        if (mounted) setState(() => _buffering = b);
      }),
      _player.stream.subtitle.listen((s) {
        if (mounted) setState(() => _embeddedText = s);
      }),
      _player.stream.tracks.listen((_) {
        if (mounted) setState(() {});
      }),
      _player.stream.error.listen((e) => log('mpv error: $e')),
      _player.stream.log.listen((l) {
        log('mpv ${l.level} ${l.prefix}: ${l.text.trim()}');
        // VideoToolbox failed (typically after the app was in the background): mpv falls back to software decoding
        // for the rest of the file, which heats the phone. Check, then retry the hardware decoder.
        if (l.prefix == 'vd' && l.text.contains('Attempting next decoding method')) {
          _hwdecTimer?.cancel();
          _hwdecTimer = Timer(const Duration(seconds: 3), () => _checkHwdec('after a decoder failure'));
        }
      }),
    ]);
    _open();
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveState());
    _scheduleHide();
    // A frame for the library ("Continue watching"): soon after opening, then every 90 s of playback.
    _firstThumb = Timer(const Duration(seconds: 25), _captureThumb);
    _thumbTimer = Timer.periodic(const Duration(seconds: 90), (_) {
      if (_playing) _captureThumb();
    });
  }

  /// Asks iOS again to hide the home bar, once the rotation to landscape (or the return to the app) is over.
  void _hideHomeBar() {
    _homeBarTimer?.cancel();
    _homeBarTimer = Timer(const Duration(milliseconds: 1500), () async {
      final r = await BackgroundTask.refreshHomeIndicator();
      if (r != null) log('player: home bar: $r');
    });
  }

  Future<void> _open() async {
    final client = _services.torbox;
    if (client == null) return;
    final saved = _services.settings.episode(_key);
    _embeddedDelay = (saved['emb_delay'] as int?) ?? 0;
    // Must wait for initialization (the default): before that media_kit's mpv handle is null and mpv crashes.
    await _native.setProperty('alang', 'ja,jpn,jp');
    await _native.setProperty('slang', 'ja,jpn,jp');
    await _native.setProperty('demuxer-cache-dir', (await getTemporaryDirectory()).path);
    if (_embeddedDelay != 0) await _native.setProperty('sub-delay', '${_embeddedDelay / 1000}');
    if (!mounted) return;
    final local = _services.downloads.localPath(widget.episode);
    _mediaUrl = local ?? client.permalink(widget.episode.torrent.id, widget.episode.file.id);
    log('player: opening ${widget.episode.file.name}${local != null ? ' (downloaded)' : ''}');
    await _player.open(Media(_mediaUrl));
    // mpv would otherwise pick the default-flagged track, often English, and we'd show it as "Japanese".
    await _player.setSubtitleTrack(SubtitleTrack.no());
    try {
      await _chooseInitialSubs(client, saved);
      await _setupTranslationTrack();
    } catch (e) {
      log('subs: $e');
    }
    if (mounted) setState(() => _subStatus = '');
    await _loadChapters();
    _hwdecTimer?.cancel();
    _hwdecTimer = Timer(const Duration(seconds: 5), () => _checkHwdec('opened'));
  }

  // ------------------------------------------------------------------ OP/ED, frames, analysis

  Future<void> _loadChapters() async {
    if (!mounted) return;
    try {
      final n = int.tryParse(await _native.getProperty('chapter-list/count')) ?? 0;
      final starts = <(int, String)>[];
      for (var i = 0; i < n; i++) {
        final t = double.tryParse(await _native.getProperty('chapter-list/$i/time')) ?? 0;
        starts.add(((t * 1000).round(), await _native.getProperty('chapter-list/$i/title')));
      }
      final src = _source;
      final spans = src is TrackSub
          ? [for (final l in src.track.lines) (src.track.videoStart(l), src.track.videoEnd(l))]
          : <(int, int)>[];
      final out = <(int, int)>[];
      for (var i = 0; i < starts.length; i++) {
        final end = i + 1 < starts.length ? starts[i + 1].$1 : _dur.inMilliseconds;
        final r = songRegion(Chapter(starts[i].$1, end, starts[i].$2), spans);
        if (r != null && r.$2 > r.$1) out.add(r);
      }
      if (n > 0) log('player: $n chapters, ${out.length} OP/ED');
      if (mounted) setState(() => _chapterSongs = out);
    } catch (e) {
      log('player: chapters: $e');
    }
  }

  void _skipSong() {
    final r = _songNow;
    if (r == null) return;
    _player.seek(Duration(milliseconds: r.$2));
    _toast('Skipped ${_fmt(Duration(milliseconds: r.$2 - _pos.inMilliseconds))}');
  }

  Future<void> _captureThumb() async {
    if (!mounted || _dur == Duration.zero || _buffering) return;
    try {
      final b = await _player.screenshot(format: 'image/jpeg');
      if (b == null) return;
      await _services.art.saveThumb(widget.episode, await scaleScreenshot(b, width: 480, quality: 75));
    } catch (e) {
      log('player: frame for the library: $e');
    }
  }

  /// Coverage and i+1 for the shown subtitle file, on a background isolate; also fills the colouring cache.
  Future<void> _analyze(TrackSub t) async {
    final dict = _services.dictionary.value;
    if (dict == null || _analyzedKey == t.key) return;
    _analyzedKey = t.key;
    final sw = Stopwatch()..start();
    try {
      final a = await analyzeTrack(
          dbPath: dict.db.path, rulesJson: dict.rulesJson, track: t.track, known: _services.known.words);
      if (!mounted || _analyzedKey != t.key) return;
      _tokens.addAll(a.tokens);
      final st = _services.settings.episode(_key);
      st['cov'] = a.summary();
      _services.settings.setEpisode(_key, st);
      log('analysis: ${t.track.lines.length} lines in ${sw.elapsedMilliseconds} ms: ${a.coverage.summary()}');
      setState(() => _analysis = a);
    } catch (e) {
      log('analysis failed: $e');
      _analyzedKey = null;
    }
  }

  void _tapTranscriptLine(SubLine l) {
    final s = _source;
    if (s is! TrackSub) return;
    _player.seek(Duration(milliseconds: s.track.videoStart(l)));
    _player.pause();
    setState(() => _pos = Duration(milliseconds: s.track.videoStart(l)));
  }

  // ------------------------------------------------------------------ hardware decoding

  /// Logs the decoder in use; if mpv has fallen back to software, re-enables the hardware decoder (a few times at
  /// most per episode, in case the hardware really can't decode this file).
  Future<void> _checkHwdec(String when) async {
    if (!mounted) return;
    try {
      final cur = await _native.getProperty('hwdec-current');
      final res = '${await _native.getProperty('width')}x${await _native.getProperty('height')}';
      log('player: decoder ${cur.isEmpty || cur == 'no' ? 'software' : cur}, $res ($when)');
      if ((cur.isEmpty || cur == 'no') && _hwdecRetries < 3) {
        _hwdecRetries++;
        await _resetHwdec();
      }
    } catch (e) {
      log('player: hwdec check: $e');
    }
  }

  /// Switching hwdec off and back on makes mpv create a fresh hardware decoder.
  Future<void> _resetHwdec() async {
    final want = await _native.getProperty('hwdec');
    await _native.setProperty('hwdec', 'no');
    await _native.setProperty('hwdec', want.isEmpty || want == 'no' ? 'auto-safe' : want);
    log('player: hardware decoder restarted (hwdec=$want)');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // iOS invalidates VideoToolbox sessions in the background; the next frame would fail and mpv would decode in
    // software from then on. Start a fresh hardware decoder on the way back instead.
    // Only after a real trip to the background (paused): Control Center or a notification only makes the app
    // "inactive", and the decoder survives that.
    if (state == AppLifecycleState.paused) _wasBackground = true;
    if (state == AppLifecycleState.resumed) _hideHomeBar();
    if (state == AppLifecycleState.resumed && _wasBackground && _dur > Duration.zero) {
      _wasBackground = false;
      _resetHwdec().catchError((Object e) => log('player: hwdec reset: $e'));
      _hwdecTimer?.cancel();
      _hwdecTimer = Timer(const Duration(seconds: 5), () => _checkHwdec('after resume'));
    }
  }

  // ------------------------------------------------------------------ episodes

  Future<void> _goToEpisode(Episode? e, int index) async {
    if (e == null) return;
    _player.pause();
    _saveState();
    if (!await confirmStream(context, e) || !mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) =>
          PlayerScreen(episode: e, showTitle: widget.showTitle, episodes: widget.episodes, index: index),
    ));
  }

  // ------------------------------------------------------------------ choosing the Japanese subtitles

  /// The remembered choice, else a Japanese file in the torrent, else a Japanese embedded track, else the show's
  /// Jimaku entry. Never a non-Japanese track: with nothing found, the player offers a Jimaku search instead.
  Future<void> _chooseInitialSubs(TorboxClient client, Map<String, dynamic> saved) async {
    final want = saved['sub'] as String?;
    final files = await _loadTorrentSubs(client, saved);
    if (!mounted) return;

    if (want != null) {
      if (want == 'none') return _select(const NoSub(), save: false);
      if (_tracks[want] case final t?) return _select(t, save: false);
      if (want.startsWith('jimaku:') && saved['jimaku_url'] is String) {
        final t = await _loadJimakuSaved(want, saved);
        if (t != null) return _select(t, save: false);
      }
      // 'emb:auto' was saved by the first player build: mpv's own pick, often English. Ignore it.
      if (want.startsWith('emb:') && want != 'emb:auto' && await _waitForTracks()) {
        final id = want.substring(4);
        if (_player.state.tracks.subtitle.any((t) => t.id == id)) return _select(EmbeddedSub(id), save: false);
      }
    }

    final jaFile = files.where((t) => t.track.language == 'ja').firstOrNull;
    if (jaFile != null) return _select(jaFile, save: false);

    if (mounted) setState(() => _subStatus = 'Checking embedded subtitles…');
    if (await _waitForTracks()) {
      final ja = _player.state.tracks.subtitle.where((t) => _jaCodes.contains(t.language?.toLowerCase())).toList()
        // Plain Japanese before SDH / CC (sound descriptions in brackets).
        ..sort((a, b) => _isSdh(a).compareTo(_isSdh(b)));
      if (ja.isNotEmpty) return _select(EmbeddedSub(ja.first.id), save: false);
    }

    final entry = jimakuEntryOf(widget.episode, _services.settings);
    if (entry != null && _services.settings.jimakuKey.isNotEmpty) {
      if (mounted) setState(() => _subStatus = 'Fetching subtitles from Jimaku…');
      final t = await _autoJimaku(entry);
      if (t != null) return _select(t, save: false);
    }
    log('subs: no Japanese subtitles found');
    if (mounted) setState(() => _needJapanese = true);
  }

  /// For the card's translation field: without an English subtitle file, mpv decodes an embedded English track as
  /// the secondary subtitle (never drawn; its text arrives as the second entry of the subtitle stream).
  Future<void> _setupTranslationTrack() async {
    if (_tracks.values.any((t) => t.track.language == 'en')) return;
    if (!await _waitForTracks()) return;
    final src = _source;
    final primary = src is EmbeddedSub ? src.trackId : null;
    final en = _player.state.tracks.subtitle
        .where((t) => {'en', 'eng', 'english'}.contains(t.language?.toLowerCase()) && t.id != primary)
        .where((t) => !RegExp(r'forced|sign|song', caseSensitive: false).hasMatch(t.title ?? ''))
        .toList();
    if (en.isEmpty) return;
    await _native.setProperty('secondary-sub-visibility', 'no');
    await _native.setProperty('secondary-sid', en.first.id);
    log('subs: English track ${en.first.id} (${en.first.title ?? ''}) for translations');
  }

  String _translationFor(int? startMs, int? endMs) {
    final en = _tracks.values.where((t) => t.track.language == 'en').firstOrNull;
    if (en != null && startMs != null && endMs != null) {
      return en.track.overlapping(startMs, endMs).map((l) => l.text.replaceAll('\n', ' ')).join(' ');
    }
    return _embeddedText.length > 1 ? cleanText(_embeddedText[1]).replaceAll('\n', ' ') : '';
  }

  int _isSdh(SubtitleTrack t) => RegExp(r'sdh|cc|hearing', caseSensitive: false).hasMatch(t.title ?? '') ? 1 : 0;

  /// Downloads the torrent's subtitle files that belong to this episode.
  Future<List<TrackSub>> _loadTorrentSubs(TorboxClient client, Map<String, dynamic> saved) async {
    final out = <TrackSub>[];
    for (final f in [...widget.episode.japaneseCandidates, ...widget.episode.englishCandidates]) {
      try {
        final bytes = await client.download(widget.episode.torrent.id, f.id);
        final key = 'file:${f.id}';
        final t = TrackSub(key, f.name, loadSubtitleFile(bytes, f.name, source: key));
        _register(t, saved);
        out.add(t);
        log('subs: ${f.name}: ${t.track.lines.length} lines, language ${t.track.language}');
      } catch (e) {
        log('subs: ${f.name} failed: $e');
      }
    }
    return out;
  }

  void _register(TrackSub t, Map<String, dynamic> saved) {
    t.track.delay = (saved['delay:${t.key}'] as int?) ?? 0;
    _tracks[t.key] = t;
  }

  /// True once mpv has listed the file's tracks (false after 20 s, e.g. a dead link).
  Future<bool> _waitForTracks() async {
    bool loaded(Tracks t) => t.audio.length > 2 || t.video.length > 2;
    if (loaded(_player.state.tracks)) return true;
    try {
      await _player.stream.tracks.firstWhere(loaded).timeout(const Duration(seconds: 20));
      return true;
    } catch (_) {
      return false;
    }
  }

  JimakuClient get _jimaku => JimakuClient(_services.settings.jimakuKey);

  /// The best file of the remembered Jimaku entry for this episode.
  Future<TrackSub?> _autoJimaku(int entryId) async {
    try {
      final files = await _jimaku.files(entryId, episode: widget.episode.number);
      final ranked = rankForEpisode(files.where((f) => f.isSubtitle || f.isArchive).toList(), (f) => f.name,
          widget.episode.number, videoName: widget.episode.file.name);
      log('jimaku: entry $entryId episode ${widget.episode.number}: ${ranked.length} candidates');
      if (ranked.isEmpty) return null;
      return await _loadJimaku(entryId, ranked.first);
    } catch (e) {
      log('jimaku: $e');
      return null;
    }
  }

  Future<TrackSub?> _loadJimakuSaved(String key, Map<String, dynamic> saved) async {
    try {
      final entry = int.parse(key.split(':')[1]);
      return await _loadJimaku(entry, JimakuFile(saved['jimaku_url'] as String, saved['jimaku_name'] as String? ?? '', 0));
    } catch (e) {
      log('jimaku: reloading $key failed: $e');
      return null;
    }
  }

  /// Downloads a Jimaku file (or the right file inside a zip) and turns it into a track.
  Future<TrackSub> _loadJimaku(int entryId, JimakuFile f) async {
    var bytes = await _jimaku.download(f);
    var name = f.name;
    if (f.isArchive) {
      final inner = rankForEpisode(subtitlesInZip(bytes), (x) => x.$1, widget.episode.number, videoName: widget.episode.file.name);
      if (inner.isEmpty) throw JimakuException('No subtitle for this episode in ${f.name}');
      (name, bytes) = inner.first;
    }
    final key = 'jimaku:$entryId:$name';
    final track = loadSubtitleFile(bytes, name.split('/').last, source: key);
    if (track.language != 'en') track.language = 'ja'; // Jimaku is Japanese subtitles; trust it over the guess
    final t = TrackSub(key, name.split('/').last, track);
    _register(t, _services.settings.episode(_key));
    _jimakuFile[key] = f;
    log('jimaku: $name: ${track.lines.length} lines');
    return t;
  }

  Future<void> _searchJimaku() async {
    final wasPlaying = _playing;
    _player.pause();
    final picked = await pickJimakuFile(
      context,
      query: cleanShowName(widget.showTitle.isNotEmpty ? widget.showTitle : widget.episode.torrent.name),
      episode: widget.episode.number,
      videoName: widget.episode.file.name,
    );
    if (picked != null) {
      final (entry, file) = picked;
      if (mounted) setState(() => _subStatus = 'Downloading ${file.name}…');
      try {
        final t = await _loadJimaku(entry.id, file);
        rememberJimakuEntry(widget.episode, entry.id, _services.settings);
        if (mounted) setState(() => _subStatus = '');
        await _select(t);
        _toast('Next episodes of this show will use ${entry.name} automatically');
      } catch (e) {
        log('jimaku: ${file.name} failed: $e');
        _toast('$e');
      }
      if (mounted) setState(() => _subStatus = '');
    }
    if (wasPlaying) _player.play();
  }

  Future<void> _select(SubSource s, {bool save = true}) async {
    if (!mounted) return; // e.g. switched episode again while this one was still loading its subtitles
    switch (s) {
      case TrackSub():
      case NoSub():
        await _player.setSubtitleTrack(SubtitleTrack.no()); // mpv doesn't need to decode a track we don't show
      case EmbeddedSub(:final trackId):
        final t = _player.state.tracks.subtitle.where((t) => t.id == trackId).firstOrNull;
        await _player.setSubtitleTrack(t ?? SubtitleTrack.no());
    }
    if (!mounted) return;
    log('subs: showing ${s.key}');
    setState(() {
      _source = s;
      if (s is! NoSub) _needJapanese = false;
      _closeLookup(resume: false);
    });
    if (save) {
      _userChose = true;
      _saveState();
    }
    if (s is TrackSub) _analyze(s);
  }

  void _maybeResume() {
    if (_resumed || _dur == Duration.zero) return;
    _resumed = true;
    if (widget.startMs case final start?) {
      _player.seek(Duration(milliseconds: start > 1500 ? start - 1500 : 0));
      _toast('Jumped to ${_fmt(Duration(milliseconds: start))}');
      return;
    }
    final pos = (_services.settings.episode(_key)['pos'] as int?) ?? 0;
    if (pos > 10000 && pos < _dur.inMilliseconds - 60000) {
      _player.seek(Duration(milliseconds: pos));
      _toast('Resumed at ${_fmt(Duration(milliseconds: pos))}');
    }
  }

  void _saveState() {
    if (_dur == Duration.zero) return;
    final st = _services.settings.episode(_key);
    st['pos'] = _pos.inMilliseconds;
    st['dur'] = _dur.inMilliseconds;
    st['played'] = DateTime.now().millisecondsSinceEpoch; // "last played", for the library order
    if (_userChose) st['sub'] = _source.key;
    st['emb_delay'] = _embeddedDelay;
    _tracks.forEach((k, t) => st['delay:$k'] = t.track.delay);
    final jf = _jimakuFile[_source.key];
    if (jf != null) {
      st['jimaku_url'] = jf.url;
      st['jimaku_name'] = jf.name;
    }
    _services.settings.setEpisode(_key, st);
  }

  @override
  void dispose() {
    _saveState();
    // Watched to the end: free the space if the user wants that.
    if (_services.settings.deleteWatched &&
        _dur > Duration.zero &&
        _dur - _pos < const Duration(seconds: 120) &&
        _services.downloads.localPath(widget.episode) != null) {
      log('player: deleting the watched download ${widget.episode.file.name}');
      _services.downloads.cancel(widget.episode);
    }
    _saveTimer?.cancel();
    _hideTimer?.cancel();
    _hwdecTimer?.cancel();
    _toastTimer?.cancel();
    _thumbTimer?.cancel();
    _firstThumb?.cancel();
    _homeBarTimer?.cancel();
    _services.known.removeListener(_onKnownChanged);
    _services.dictionary.removeListener(_onDictionary);
    WidgetsBinding.instance.removeObserver(this);
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    // When switching episodes the next player is already open: leave it landscape.
    if (--_openPlayers == 0) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      playerClosed.value++;
    }
    super.dispose();
  }

  // ------------------------------------------------------------------ subtitles

  String get _currentText {
    switch (_source) {
      case TrackSub(:final track):
        return track.lineAt(_pos.inMilliseconds)?.text ?? '';
      case EmbeddedSub():
        return _embeddedText.isEmpty ? '' : cleanText(_embeddedText.first);
      case NoSub():
        return '';
    }
  }

  void _lineStep(int dir) {
    final s = _source;
    if (s is TrackSub) {
      final t = s.track;
      if (t.lines.isEmpty) return;
      final ms = _pos.inMilliseconds;
      final cur = t.lineAt(ms);
      int idx;
      if (dir == 0) {
        idx = cur?.index ?? t.nearestIndex(ms);
      } else if (dir < 0) {
        // In the first 3 s of a line, back means the previous line; later, the start of the current one.
        idx = cur != null && ms - t.videoStart(cur) > 3000 ? cur.index : t.nearestIndex(ms) - (cur != null ? 1 : 0);
      } else {
        idx = t.nearestIndex(ms) + 1;
        if (cur == null && t.nearestIndex(ms) == 0 && ms < t.videoStart(t.lines.first)) idx = 0;
      }
      idx = idx.clamp(0, t.lines.length - 1);
      _player.seek(Duration(milliseconds: t.videoStart(t.lines[idx])));
    } else if (s is EmbeddedSub) {
      _native.command(['sub-seek', '$dir']);
    }
  }

  void _shiftDelay(int deltaMs) {
    final s = _source;
    if (s is TrackSub) {
      s.track.delay += deltaMs;
      _toast('Subtitle delay ${(s.track.delay / 1000).toStringAsFixed(1)} s');
    } else if (s is EmbeddedSub) {
      _embeddedDelay += deltaMs;
      _native.setProperty('sub-delay', '${_embeddedDelay / 1000}');
      _toast('Subtitle delay ${(_embeddedDelay / 1000).toStringAsFixed(1)} s');
    }
    setState(() {});
    _saveState();
  }

  // ------------------------------------------------------------------ unknown-word colours

  /// The dictionary finished unpacking after the subtitles loaded: analyse now.
  void _onDictionary() {
    final s = _source;
    if (mounted && s is TrackSub) _analyze(s);
  }

  void _onKnownChanged() {
    if (mounted) setState(() {});
  }

  /// Marks for [text] once it's tokenized (queued otherwise: the line shows uncoloured for a moment).
  List<WordMark> _marksFor(String text, {bool queue = true}) {
    final known = _services.known;
    if (text.isEmpty || !_services.settings.highlightUnknown) return const [];
    final toks = _tokens[text];
    if (toks == null) {
      if (queue) _queueTokenize(text);
      return const [];
    }
    final out = <WordMark>[];
    for (final t in toks) {
      final st = known.words.tokenStatus(t);
      final ws = switch (st) {
        null when isVocabulary(t) && known.hasSnapshot => WordState.unknown,
        'mined' => WordState.mined,
        'new' => WordState.newCard,
        'learning' => WordState.learning,
        _ => null,
      };
      if (ws != null) out.add((t.start, t.end, ws));
    }
    return out;
  }

  /// The next few lines, so they're coloured as soon as they appear.
  void _tokenizeAhead() {
    final src = _source;
    if (src is! TrackSub || !_services.settings.highlightUnknown) return;
    final t = src.track;
    if (t.lines.isEmpty) return;
    final i = t.nearestIndex(_pos.inMilliseconds);
    for (var j = i; j < t.lines.length && j <= i + 3; j++) {
      _queueTokenize(t.lines[j].text);
    }
  }

  void _queueTokenize(String text) {
    if (_tokens.containsKey(text) || !_tokenQueue.add(text) || _tokenizing) return;
    _tokenizing = true;
    Timer(Duration.zero, _tokenizeNext);
  }

  void _tokenizeNext() {
    final dict = _services.dictionary.value;
    if (!mounted || dict == null || _tokenQueue.isEmpty) {
      _tokenizing = false;
      return;
    }
    final text = _tokenQueue.first;
    _tokenQueue.remove(text);
    try {
      _tokens[text] = tokenize(dict.translator, text);
    } catch (e) {
      _tokens[text] = const [];
      log('tokenize: $e');
    }
    if (text == _shownText) setState(() {});
    Timer(const Duration(milliseconds: 20), _tokenizeNext); // one line at a time, so frames keep flowing
  }

  // ------------------------------------------------------------------ lookup

  void _lookup(int index) {
    final dict = _services.dictionary.value;
    if (dict == null) {
      _toast(_services.dictionaryStatus.value.isEmpty ? 'Dictionary not ready' : _services.dictionaryStatus.value);
      return;
    }
    final text = _currentText;
    if (index >= text.length) return;
    final sw = Stopwatch()..start();
    final results = dict.translator.findTerms(text.substring(index));
    log('lookup "${text.substring(index, (index + 8).clamp(0, text.length))}": ${results.length} results in ${sw.elapsedMilliseconds} ms');
    if (results.isEmpty) {
      setState(() => _highlight = TextRange(start: index, end: index + 1));
      return;
    }
    if (_playing && _services.settings.pauseOnLookup) {
      _player.pause();
      _pausedByLookup = true;
    }
    _lookupIndex = index;
    _lookupStartMs = _lookupEndMs = null;
    final src = _source;
    if (src is TrackSub) {
      final line = src.track.lineAt(_pos.inMilliseconds);
      if (line != null) {
        _lookupStartMs = src.track.videoStart(line);
        _lookupEndMs = src.track.videoEnd(line);
      }
      _lookupTranslation = _translationFor(_lookupStartMs, _lookupEndMs);
    } else {
      _lookupTranslation = _translationFor(null, null);
      _embeddedTiming();
    }
    if (text != _lookupText) _added.clear();
    setState(() {
      _results = results;
      _lookupText = text;
      _highlight = TextRange(start: index, end: index + results.first.length);
      _controls = false;
    });
  }

  /// mpv knows the current embedded subtitle's start and end.
  Future<void> _embeddedTiming() async {
    try {
      final a = double.tryParse(await _native.getProperty('sub-start'));
      final b = double.tryParse(await _native.getProperty('sub-end'));
      if (a != null && b != null && b > a) {
        _lookupStartMs = (a * 1000).round();
        _lookupEndMs = (b * 1000).round();
      }
    } catch (e) {
      log('sub-start/sub-end: $e');
    }
  }

  String _entryKey(LookupResult r) => '${r.entry.expression}|${r.entry.reading}';

  void _addCard(LookupResult r) {
    final s = _services;
    final client = s.torbox;
    final id = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final title = widget.showTitle.isNotEmpty ? widget.showTitle : cleanShowName(widget.episode.torrent.name);
    final number = widget.episode.number;
    final season = widget.episode.season;
    final source = '$title ${number != null ? '${season == 1 ? '' : 'S$season'}E$number' : widget.episode.title}';
    final card = CardData(
      entry: r.entry,
      sentence: _lookupText,
      wordStart: _lookupIndex,
      wordLen: r.length,
      translation: _lookupTranslation,
      source: source,
      timestampMs: _lookupStartMs ?? _pos.inMilliseconds,
    );
    final start = _lookupStartMs, end = _lookupEndMs;
    final jobs = <String, Future<(Uint8List, String)>>{
      'screenshot': _player.screenshot(format: 'image/jpeg').then((b) async {
        if (b == null) throw StateError('no video frame');
        return (await scaleScreenshot(b), 'jpg');
      }),
      if (WordVoice.supported)
        'word-audio': s.voice
            .speak(r.entry.reading.isNotEmpty ? r.entry.reading : r.entry.expression)
            .then((w) => (w, 'wav')),
      if (client != null && _mediaUrl.isNotEmpty && start != null && end != null)
        'sentence-audio': s.clipper
            .clip(
              _mediaUrl, // a downloaded episode clips from the local file: instant
              startMs: start > 150 ? start - 150 : 0,
              endMs: end + 250,
              audioTrack: _player.state.track.audio.id,
            )
            .then((w) => (w, 'wav')),
    };
    s.cards.add(
      QueuedCard(
        id: id,
        word: r.entry.reading.isNotEmpty && r.entry.reading != r.entry.expression
            ? '${r.entry.expression}【${r.entry.reading}】'
            : r.entry.expression,
        sentence: _lookupText,
        fields: renderQueuedFields(hiyouFields, card),
        deck: s.settings.ankiDeck,
        noteType: s.settings.ankiNoteType,
        tags: ['kagayaku', if (title.isNotEmpty) tagify(title)],
        torrentId: widget.episode.torrent.id,
        fileId: widget.episode.file.id,
        timestampMs: _lookupStartMs ?? _pos.inMilliseconds,
        show: title,
        episodeTitle: widget.episode.title,
      ),
      jobs,
    );
    s.known.addMined(r.entry.expression);
    setState(() => _added.add(_entryKey(r)));
    _toast(start == null ? 'Queued for Anki (no line timing, so no sentence audio)' : 'Queued for Anki');
  }

  void _closeLookup({bool resume = true}) {
    if (_results == null && _highlight == null) return;
    _results = null;
    _highlight = null;
    if (resume && _pausedByLookup) _player.play();
    _pausedByLookup = false;
  }

  // ------------------------------------------------------------------ chrome

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing) setState(() => _controls = false);
    });
  }

  void _tapVideo() {
    setState(() {
      if (_results != null || _highlight != null) {
        _closeLookup();
      } else {
        _controls = !_controls;
      }
    });
    if (_controls) _scheduleHide();
  }

  void _toast(String msg) {
    if (!mounted) return;
    setState(() => _toastMsg = msg);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _toastMsg = null);
    });
  }

  String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  String _trackLabel(String? language, String? title, String id) =>
      [language, title].whereType<String>().where((s) => s.isNotEmpty).join(' · ').ifEmpty('Track $id');

  Future<void> _chooseSubtitles() async {
    final embedded = _player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final pending = [...widget.episode.japaneseCandidates, ...widget.episode.englishCandidates]
        .where((f) => !_tracks.containsKey('file:${f.id}'));
    Icon radio(bool on) => Icon(on ? Icons.radio_button_checked : Icons.radio_button_off);
    final choice = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Japanese subtitles', style: TextStyle(fontWeight: FontWeight.bold))),
          for (final t in _tracks.values)
            ListTile(
              leading: radio(_source.key == t.key),
              title: Text(t.label, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${t.key.startsWith('jimaku:') ? 'Jimaku' : 'File in the torrent'} · '
                  '${t.track.lines.length} lines · ${t.track.language.ifEmpty('?')}'),
              onTap: () => Navigator.pop(ctx, t),
            ),
          for (final f in pending)
            ListTile(enabled: false, leading: radio(false), title: Text(f.name), subtitle: const Text('Loading…')),
          for (final t in embedded)
            ListTile(
              leading: radio(_source.key == 'emb:${t.id}'),
              title: Text(_trackLabel(t.language, t.title, t.id)),
              subtitle: const Text('Embedded · current line only'),
              onTap: () => Navigator.pop(ctx, EmbeddedSub(t.id)),
            ),
          ListTile(leading: radio(_source is NoSub), title: const Text('Off'), onTap: () => Navigator.pop(ctx, const NoSub())),
          ListTile(
            leading: const Icon(Icons.search),
            title: const Text('Search Jimaku…'),
            onTap: () => Navigator.pop(ctx, 'jimaku'),
          ),
        ]),
      ),
    );
    if (choice is SubSource) await _select(choice);
    if (choice == 'jimaku') await _searchJimaku();
  }

  Future<void> _chooseAudio() async {
    final tracks = _player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final cur = _player.state.track.audio.id;
    final choice = await showModalBottomSheet<AudioTrack>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          for (final t in tracks)
            ListTile(
              leading: Icon(t.id == cur ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(_trackLabel(t.language, t.title, t.id)),
              onTap: () => Navigator.pop(ctx, t),
            ),
        ]),
      ),
    );
    if (choice != null) await _player.setAudioTrack(choice);
  }

  @override
  Widget build(BuildContext context) {
    final text = _results != null ? _lookupText : _currentText;
    final size = MediaQuery.sizeOf(context);
    final panelWidth = (size.width * 0.45).clamp(280.0, 460.0);
    final subSize = _services.settings.subtitleSize;
    final chrome = _controls && _results == null;
    final next = _nextEp;
    final src = _source;
    final showTranscript = _transcript && _results == null && src is TrackSub;
    final sidePanel = _results != null || showTranscript;
    final song = _songNow;
    _shownText = text;
    final marks = _marksFor(text);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _tapVideo,
            onDoubleTap: () => _lineStep(0),
            child: Video(
              controller: _video,
              controls: NoVideoControls,
              subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
            ),
          ),
        ),
        if (_buffering) const Center(child: CircularProgressIndicator()),
        if (_subStatus.isNotEmpty || _needJapanese)
          Positioned(
            top: 56,
            left: 0,
            right: 0,
            child: Center(
              child: _needJapanese
                  ? FilledButton.icon(
                      icon: const Icon(Icons.search),
                      label: const Text('No Japanese subtitles · Find on Jimaku'),
                      onPressed: _searchJimaku,
                    )
                  : Chip(label: Text(_subStatus)),
            ),
          ),
        if (chrome) ..._chrome(),
        if (!sidePanel && (song != null || (_nearEnd && next != null)))
          Positioned(
            top: chrome ? 64 : 16,
            right: 16,
            child: SafeArea(
              left: false,
              child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (song != null)
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.fast_forward),
                    label: Text(song.$1 < _dur.inMilliseconds / 2 ? 'Skip opening' : 'Skip ending'),
                    onPressed: _skipSong,
                  ),
                if (song != null && _nearEnd && next != null) const SizedBox(height: 8),
                if (_nearEnd && next != null)
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.skip_next),
                    label: Text('Next: ${next.title}'),
                    onPressed: () => _goToEpisode(next, widget.index + 1),
                  ),
              ]),
            ),
          ),
        if (showTranscript)
          Positioned(
            top: 12,
            bottom: 12,
            right: 12,
            width: panelWidth,
            child: SafeArea(
              left: false,
              child: TranscriptPanel(
                track: src.track,
                currentIndex: src.track.lineAt(_pos.inMilliseconds)?.index ?? -1,
                marksFor: (t) => _marksFor(t, queue: false),
                unknownByLine: _analysis?.unknownByLine,
                summary: _analysis?.coverage.summary() ?? '',
                onTapLine: _tapTranscriptLine,
                onClose: () => setState(() => _transcript = false),
              ),
            ),
          ),
        // The subtitle line, above the controls (a tap on the text is always a lookup, never the scrubber), and left
        // of the lookup panel when it's open.
        Positioned(
          left: 24,
          right: sidePanel ? panelWidth + 24 : 24,
          bottom: chrome ? 64 : 20,
          child: Center(
            child: SubtitleView(
              text: text,
              fontSize: subSize,
              highlight: _highlight,
              marks: marks,
              onTapChar: _lookup,
              onSwipe: _lineStep,
            ),
          ),
        ),
        if (_toastMsg != null)
          Positioned(
            top: chrome ? 64 : 12,
            left: 0,
            right: sidePanel ? panelWidth + 24 : 0,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(color: const Color(0xDD202020), borderRadius: BorderRadius.circular(20)),
                  child: Text(_toastMsg!, style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          ),
        if (_results != null)
          Positioned(
            top: 12,
            bottom: 12,
            right: 12,
            width: panelWidth,
            child: SafeArea(
              left: false,
              child: LookupPanel(
                results: _results!,
                onClose: () => setState(() => _closeLookup()),
                onAdd: _addCard,
                isAdded: (r) => _added.contains(_entryKey(r)),
              ),
            ),
          ),
      ]),
    );
  }

  List<Widget> _chrome() {
    final s = _source;
    final delay = s is TrackSub ? s.track.delay : (s is EmbeddedSub ? _embeddedDelay : 0);
    final hasEpisodes = widget.episodes.length > 1;
    Widget delayButton(int sign) => GestureDetector(
          onLongPress: () => _shiftDelay(sign * 1000), // long-press: whole seconds (another release's timing)
          child: TextButton(onPressed: () => _shiftDelay(sign * 100), child: Text(sign < 0 ? '−0.1s' : '+0.1s')),
        );
    Widget lineButton(String label, IconData icon, int dir, {bool iconAfter = false}) => TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          onPressed: () {
            _lineStep(dir);
            _scheduleHide();
          },
          icon: Icon(icon),
          iconAlignment: iconAfter ? IconAlignment.end : IconAlignment.start,
          label: Text(label),
        );
    Widget seekButton(String tip, IconData icon, int seconds) => IconButton(
          tooltip: tip,
          color: Colors.white,
          iconSize: 30,
          icon: Icon(icon),
          onPressed: () {
            _player.seek(_pos + Duration(seconds: seconds));
            _scheduleHide();
          },
        );
    final sliderValue = _dragMs ?? (_dur.inMilliseconds == 0 ? 0.0 : _pos.inMilliseconds.clamp(0, _dur.inMilliseconds).toDouble());
    return [
      // Top bar: back, episodes, title, subtitle delay, tracks, Anki queue.
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xAA000000), Color(0x00000000)]),
          ),
          child: SafeArea(
            bottom: false,
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () async {
                  await _captureThumb().timeout(const Duration(seconds: 1), onTimeout: () {});
                  if (mounted) Navigator.pop(context);
                },
              ),
              if (hasEpisodes) ...[
                IconButton(
                  tooltip: 'Previous episode',
                  icon: const Icon(Icons.skip_previous),
                  onPressed: _prevEp == null ? null : () => _goToEpisode(_prevEp, widget.index - 1),
                ),
                IconButton(
                  tooltip: 'Next episode',
                  icon: const Icon(Icons.skip_next),
                  onPressed: _nextEp == null ? null : () => _goToEpisode(_nextEp, widget.index + 1),
                ),
              ],
              Expanded(
                child: Text('${widget.episode.title} · ${widget.episode.file.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              delayButton(-1),
              Text('${delay >= 0 ? '+' : ''}${(delay / 1000).toStringAsFixed(1)}s', style: const TextStyle(color: Colors.white70)),
              delayButton(1),
              IconButton(
                tooltip: 'Transcript',
                icon: Icon(_transcript ? Icons.view_list : Icons.view_list_outlined),
                onPressed: s is TrackSub ? () => setState(() => _transcript = !_transcript) : null,
              ),
              IconButton(tooltip: 'Subtitles', icon: const Icon(Icons.subtitles), onPressed: _chooseSubtitles),
              IconButton(tooltip: 'Audio', icon: const Icon(Icons.audiotrack), onPressed: _chooseAudio),
              AnkiQueueButton(beforeSend: () => _player.pause(), onMessage: _toast),
            ]),
          ),
        ),
      ),
      // Middle: line navigation, ±10 s, play/pause. Taps around it still reach the video.
      Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: const Color(0x66000000), borderRadius: BorderRadius.circular(40)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              lineButton('Line', Icons.chevron_left, -1),
              seekButton('Back 10 s', Icons.replay_10, -10),
              IconButton(
                color: Colors.white,
                iconSize: 52,
                icon: Icon(_playing ? Icons.pause_circle : Icons.play_circle),
                onPressed: () {
                  _player.playOrPause();
                  _scheduleHide();
                },
              ),
              seekButton('Forward 10 s', Icons.forward_10, 10),
              lineButton('Line', Icons.chevron_right, 1, iconAfter: true),
            ]),
            lineButton('Replay line', Icons.replay, 0),
          ]),
        ),
      ),
      // Bottom: a slim scrubber at the very edge, away from the subtitle line.
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Color(0xAA000000), Color(0x00000000)]),
          ),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 40,
              child: Row(children: [
                const SizedBox(width: 16),
                Text(_fmt(Duration(milliseconds: sliderValue.round())), style: const TextStyle(color: Colors.white70)),
                Expanded(
                  child: Slider(
                    value: sliderValue,
                    max: _dur.inMilliseconds == 0 ? 1 : _dur.inMilliseconds.toDouble(),
                    onChangeStart: (v) => _hideTimer?.cancel(),
                    onChanged: (v) => setState(() => _dragMs = v),
                    onChangeEnd: (v) {
                      _player.seek(Duration(milliseconds: v.round()));
                      setState(() {
                        _pos = Duration(milliseconds: v.round());
                        _dragMs = null;
                      });
                      _scheduleHide();
                    },
                  ),
                ),
                Text(_fmt(_dur), style: const TextStyle(color: Colors.white70)),
                const SizedBox(width: 16),
              ]),
            ),
          ),
        ),
      ),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
