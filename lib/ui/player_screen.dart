// The player: TorBox stream via mpv, the app's own Japanese subtitle line (tap a word to look it up), line
// navigation, subtitle/audio track choice, subtitle delay and resume.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' hide SubtitleView;
import 'package:path_provider/path_provider.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../app/settings.dart';
import '../core/dictionary/translator.dart';
import '../core/subtitles/model.dart';
import '../core/subtitles/parser.dart';
import '../spike/log.dart';
import '../torbox/client.dart';
import 'lookup_panel.dart';
import 'subtitle_view.dart';

/// Where the Japanese line comes from: a subtitle file from the torrent (full track: line navigation, later the
/// transcript), an embedded track decoded by mpv (current line only), or nothing.
sealed class SubSource {
  const SubSource();
  String get key;
}

class FileSub extends SubSource {
  const FileSub(this.file, this.track);
  final TorboxFile file;
  final SubTrack track;
  @override
  String get key => 'file:${file.id}';
}

class EmbeddedSub extends SubSource {
  const EmbeddedSub(this.trackId);
  final String trackId; // mpv sid, or 'auto'
  @override
  String get key => 'emb:$trackId';
}

class NoSub extends SubSource {
  const NoSub();
  @override
  String get key => 'none';
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.episode});
  final Episode episode;
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final _services = AppServices.instance;
  late final Player _player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
  late final VideoController _video = VideoController(_player);
  NativePlayer get _native => _player.platform as NativePlayer;
  final List<StreamSubscription> _subs = [];
  late final String _key = episodeKey(widget.episode.torrent.id, widget.episode.file.id);

  Duration _pos = Duration.zero, _dur = Duration.zero;
  bool _playing = false, _buffering = true;
  List<String> _embeddedText = const [];
  SubSource _source = const EmbeddedSub('auto');
  final Map<int, SubTrack> _fileTracks = {}; // downloaded subtitle files, by TorBox file id
  int _embeddedDelay = 0; // ms, for mpv's sub-delay
  bool _resumed = false;
  Timer? _saveTimer, _hideTimer;
  bool _controls = true;

  // Lookup state
  List<LookupResult>? _results;
  TextRange? _highlight;
  String _lookupText = '';
  bool _pausedByLookup = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _subs.addAll([
      _player.stream.position.listen((p) {
        if (mounted) setState(() => _pos = p);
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
      _player.stream.log.listen((l) => log('mpv ${l.level} ${l.prefix}: ${l.text.trim()}')),
    ]);
    _open();
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveState());
    _scheduleHide();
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
    log('player: opening ${widget.episode.file.name}');
    await _player.open(Media(client.permalink(widget.episode.torrent.id, widget.episode.file.id)));
    _loadFileSubs(client, saved);
  }

  /// Downloads the torrent's Japanese subtitle files; switches to the first one that really is Japanese, unless the
  /// user chose another source for this episode before.
  Future<void> _loadFileSubs(TorboxClient client, Map<String, dynamic> saved) async {
    final want = saved['sub'] as String?;
    for (final f in [...widget.episode.japaneseCandidates, ...widget.episode.englishCandidates]) {
      try {
        final bytes = await client.download(widget.episode.torrent.id, f.id);
        final track = loadSubtitleFile(bytes, f.name, source: 'file:${f.id}');
        track.delay = (saved['delay:${f.id}'] as int?) ?? 0;
        _fileTracks[f.id] = track;
        log('subs: ${f.name}: ${track.lines.length} lines, language ${track.language}');
        if (!mounted) return;
        final chosen = want == null ? track.language == 'ja' && _source is! FileSub : want == 'file:${f.id}';
        if (chosen) await _select(FileSub(f, track), save: false);
        setState(() {});
      } catch (e) {
        log('subs: ${f.name} failed: $e');
      }
    }
    if (want != null && want.startsWith('emb:') && mounted) {
      await _select(EmbeddedSub(want.substring(4)), save: false);
    } else if (want == 'none' && mounted) {
      await _select(const NoSub(), save: false);
    }
  }

  Future<void> _select(SubSource s, {bool save = true}) async {
    switch (s) {
      case FileSub():
      case NoSub():
        await _player.setSubtitleTrack(SubtitleTrack.no()); // mpv doesn't need to decode a track we don't show
      case EmbeddedSub(:final trackId):
        final t = _player.state.tracks.subtitle.where((t) => t.id == trackId).firstOrNull;
        await _player.setSubtitleTrack(t ?? SubtitleTrack.auto());
    }
    if (!mounted) return;
    setState(() {
      _source = s;
      _closeLookup(resume: false);
    });
    if (save) _saveState();
  }

  void _maybeResume() {
    if (_resumed || _dur == Duration.zero) return;
    _resumed = true;
    final pos = (_services.settings.episode(_key)['pos'] as int?) ?? 0;
    if (pos > 10000 && pos < _dur.inMilliseconds - 60000) {
      _player.seek(Duration(milliseconds: pos));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Resumed at ${_fmt(Duration(milliseconds: pos))}')));
    }
  }

  void _saveState() {
    if (_dur == Duration.zero) return;
    final st = _services.settings.episode(_key);
    st['pos'] = _pos.inMilliseconds;
    st['dur'] = _dur.inMilliseconds;
    st['sub'] = _source.key;
    st['emb_delay'] = _embeddedDelay;
    _fileTracks.forEach((id, t) => st['delay:$id'] = t.delay);
    _services.settings.setEpisode(_key, st);
  }

  @override
  void dispose() {
    _saveState();
    _saveTimer?.cancel();
    _hideTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ------------------------------------------------------------------ subtitles

  SubLine? get _currentLine {
    final s = _source;
    return s is FileSub ? s.track.lineAt(_pos.inMilliseconds) : null;
  }

  String get _currentText {
    switch (_source) {
      case FileSub():
        return _currentLine?.text ?? '';
      case EmbeddedSub():
        return _embeddedText.isEmpty ? '' : cleanText(_embeddedText.first);
      case NoSub():
        return '';
    }
  }

  void _lineStep(int dir) {
    final s = _source;
    if (s is FileSub) {
      final t = s.track;
      if (t.lines.isEmpty) return;
      final ms = _pos.inMilliseconds;
      final cur = t.lineAt(ms);
      int idx;
      if (dir == 0) {
        idx = cur?.index ?? t.nearestIndex(ms);
      } else if (dir < 0) {
        // Back to the start of the current line first if we're well into it, else the previous line.
        idx = cur != null && ms - t.videoStart(cur) > 1500 ? cur.index : t.nearestIndex(ms) - (cur != null ? 1 : 0);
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
    if (s is FileSub) {
      s.track.delay += deltaMs;
      _toast('Subtitle delay ${s.track.delay} ms');
    } else if (s is EmbeddedSub) {
      _embeddedDelay += deltaMs;
      _native.setProperty('sub-delay', '${_embeddedDelay / 1000}');
      _toast('Subtitle delay $_embeddedDelay ms');
    }
    setState(() {});
    _saveState();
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
    setState(() {
      _results = results;
      _lookupText = text;
      _highlight = TextRange(start: index, end: index + results.first.length);
      _controls = false;
    });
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
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  Future<void> _chooseSubtitles() async {
    final embedded = _player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final files = [...widget.episode.japaneseCandidates, ...widget.episode.englishCandidates];
    final choice = await showModalBottomSheet<SubSource>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Japanese subtitles', style: TextStyle(fontWeight: FontWeight.bold))),
          for (final f in files)
            ListTile(
              leading: Icon(_source.key == 'file:${f.id}' ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(_fileTracks[f.id] == null
                  ? 'File in the torrent · loading…'
                  : 'File in the torrent · ${_fileTracks[f.id]!.lines.length} lines · ${_fileTracks[f.id]!.language}'),
              enabled: _fileTracks[f.id] != null,
              onTap: () => Navigator.pop(ctx, FileSub(f, _fileTracks[f.id]!)),
            ),
          for (final t in embedded)
            ListTile(
              leading: Icon(_source.key == 'emb:${t.id}' ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text([t.language, t.title].whereType<String>().where((s) => s.isNotEmpty).join(' · ').ifEmpty('Track ${t.id}')),
              subtitle: const Text('Embedded · current line only'),
              onTap: () => Navigator.pop(ctx, EmbeddedSub(t.id)),
            ),
          ListTile(
            leading: Icon(_source is NoSub ? Icons.radio_button_checked : Icons.radio_button_off),
            title: const Text('Off'),
            onTap: () => Navigator.pop(ctx, const NoSub()),
          ),
        ]),
      ),
    );
    if (choice != null) await _select(choice);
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
              title: Text([t.language, t.title].whereType<String>().where((s) => s.isNotEmpty).join(' · ').ifEmpty('Track ${t.id}')),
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
        if (_buffering)
          const Center(child: CircularProgressIndicator()),
        // The subtitle line: above the controls when they're shown, left of the lookup panel when it's open.
        Positioned(
          left: 24,
          right: _results != null ? panelWidth + 24 : 24,
          bottom: _controls ? 96 : 20,
          child: Center(
            child: SubtitleView(
              text: text,
              fontSize: subSize,
              highlight: _highlight,
              onTapChar: _lookup,
              onSwipe: _lineStep,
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
              child: LookupPanel(results: _results!, onClose: () => setState(() => _closeLookup())),
            ),
          ),
        if (_controls && _results == null) ..._chrome(),
      ]),
    );
  }

  List<Widget> _chrome() {
    final s = _source;
    final delay = s is FileSub ? s.track.delay : (s is EmbeddedSub ? _embeddedDelay : 0);
    return [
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
              IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
              Expanded(
                child: Text('${widget.episode.title} · ${widget.episode.file.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              TextButton(onPressed: () => _shiftDelay(-100), child: const Text('−0.1s')),
              Text('${delay >= 0 ? '+' : ''}${(delay / 1000).toStringAsFixed(1)}s', style: const TextStyle(color: Colors.white70)),
              TextButton(onPressed: () => _shiftDelay(100), child: const Text('+0.1s')),
              IconButton(tooltip: 'Subtitles', icon: const Icon(Icons.subtitles), onPressed: _chooseSubtitles),
              IconButton(tooltip: 'Audio', icon: const Icon(Icons.audiotrack), onPressed: _chooseAudio),
            ]),
          ),
        ),
      ),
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
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                const SizedBox(width: 16),
                Text(_fmt(_pos), style: const TextStyle(color: Colors.white70)),
                Expanded(
                  child: Slider(
                    value: _dur.inMilliseconds == 0 ? 0 : _pos.inMilliseconds.clamp(0, _dur.inMilliseconds).toDouble(),
                    max: _dur.inMilliseconds == 0 ? 1 : _dur.inMilliseconds.toDouble(),
                    onChanged: (v) => setState(() => _pos = Duration(milliseconds: v.round())),
                    onChangeEnd: (v) => _player.seek(Duration(milliseconds: v.round())),
                  ),
                ),
                Text(_fmt(_dur), style: const TextStyle(color: Colors.white70)),
                const SizedBox(width: 16),
              ]),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(tooltip: 'Previous line', icon: const Icon(Icons.skip_previous), onPressed: () => _lineStep(-1)),
                IconButton(tooltip: 'Back 10 s', icon: const Icon(Icons.replay_10), onPressed: () => _player.seek(_pos - const Duration(seconds: 10))),
                IconButton(
                  iconSize: 40,
                  icon: Icon(_playing ? Icons.pause_circle : Icons.play_circle),
                  onPressed: () {
                    _player.playOrPause();
                    _scheduleHide();
                  },
                ),
                IconButton(tooltip: 'Forward 10 s', icon: const Icon(Icons.forward_10), onPressed: () => _player.seek(_pos + const Duration(seconds: 10))),
                IconButton(tooltip: 'Next line', icon: const Icon(Icons.skip_next), onPressed: () => _lineStep(1)),
                IconButton(tooltip: 'Replay line', icon: const Icon(Icons.replay), onPressed: () => _lineStep(0)),
              ]),
            ]),
          ),
        ),
      ),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// For tests and the Diagnostics screen: whether we're on a platform where the player works.
bool get playerSupported => Platform.isIOS || Platform.isAndroid || Platform.isWindows || Platform.isMacOS;
