// Kagayaku Mobile: phase-0 spike app. See PLAN.md §7.
//   S0  this app builds in the cloud and runs on the iPhone
//   S1  TorBox tab: stream a permalink with media_kit (HEVC 10-bit, seeking, Japanese audio)
//   S2  Anki tab: AnkiMobile addnote with media served from 127.0.0.1
//   S3  FFmpeg tab: Dart FFI into media_kit's libavformat, seek + read a remote MKV
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'spike/libav_probe.dart';
import 'spike/log.dart';
import 'spike/media_server.dart';
import 'spike/torbox.dart';
import 'spike/wav.dart';

/// Shared spike state.
class Spike {
  static MediaServer? server;
  static String lastUrl = ''; // last permalink played, reused by the FFmpeg tab
  static Uint8List? lastScreenshot; // JPEG from the player, used by the Anki test card
  static final settings = _Settings();
}

class _Settings {
  Map<String, String> values = {};
  late File _file;

  Future<void> load() async {
    final dir = await getApplicationSupportDirectory();
    _file = File('${dir.path}${Platform.pathSeparator}spike_settings.json');
    if (await _file.exists()) {
      values = Map<String, String>.from(jsonDecode(await _file.readAsString()) as Map);
    }
  }

  String get(String k, [String d = '']) => values[k] ?? d;
  Future<void> set(String k, String v) async {
    values[k] = v;
    await _file.writeAsString(jsonEncode(values));
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await SpikeLog.instance.init();
  await Spike.settings.load();
  try {
    Spike.server = await MediaServer.start();
  } catch (e) {
    log('media server failed: $e');
  }
  runApp(const SpikeApp());
}

class SpikeApp extends StatefulWidget {
  const SpikeApp({super.key});
  @override
  State<SpikeApp> createState() => _SpikeAppState();
}

class _SpikeAppState extends State<SpikeApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Lifecycle timestamps matter for S2: they show when iOS backgrounds/suspends us relative to AnkiMobile's fetches.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => log('lifecycle: ${state.name}');

  // kagayaku://… deep links (AnkiMobile's x-success) arrive here.
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    log('deep link received: ${routeInformation.uri}');
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kagayaku Spike',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF466EBE), brightness: Brightness.dark, useMaterial3: true),
      home: const DefaultTabController(
        length: 4,
        child: Scaffold(
          appBar: TabBar(tabs: [
            Tab(text: 'TorBox'),
            Tab(text: 'Anki'),
            Tab(text: 'FFmpeg'),
            Tab(text: 'Log'),
          ]),
          body: SafeArea(child: TabBarView(children: [TorboxTab(), AnkiTab(), LibavTab(), LogTab()])),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- S1: TorBox + player

class TorboxTab extends StatefulWidget {
  const TorboxTab({super.key});
  @override
  State<TorboxTab> createState() => _TorboxTabState();
}

class _TorboxTabState extends State<TorboxTab> {
  late final TextEditingController _key = TextEditingController(text: Spike.settings.get('torbox_key'));
  List<TorboxTorrent> _torrents = [];
  bool _loading = false;
  String? _error;

  Future<void> _load({bool bypass = false}) async {
    await Spike.settings.set('torbox_key', _key.text.trim());
    setState(() => (_loading = true, _error = null));
    try {
      final list = await TorboxClient(_key.text.trim()).myList(bypassCache: bypass);
      log('TorBox: ${list.length} torrents');
      setState(() => _torrents = list);
    } catch (e) {
      log('TorBox error: $e');
      setState(() => _error = '$e');
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final client = TorboxClient(_key.text.trim());
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _key,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'TorBox API key', isDense: true),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _loading ? null : () => _load(bypass: true), child: const Text('Load')),
        ]),
      ),
      if (_loading) const LinearProgressIndicator(),
      if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_error!, style: const TextStyle(color: Colors.redAccent))),
      Expanded(
        child: ListView(children: [
          for (final t in _torrents)
            ExpansionTile(
              title: Text(t.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${fmtSize(t.size)} · ${t.state} · ${t.files.length} files'),
              children: [
                for (final f in t.files.where((f) => f.isVideo || f.isSubtitle))
                  ListTile(
                    dense: true,
                    leading: Icon(f.isVideo ? Icons.movie : Icons.subtitles),
                    title: Text(f.name),
                    subtitle: Text(fmtSize(f.size)),
                    onTap: f.isVideo
                        ? () {
                            final url = client.permalink(t.id, f.id);
                            Spike.lastUrl = url;
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerPage(url: url, title: f.name)));
                          }
                        : null,
                    trailing: f.isVideo
                        ? IconButton(
                            tooltip: 'Check HTTP range support',
                            icon: const Icon(Icons.network_check),
                            onPressed: () async {
                              final messenger = ScaffoldMessenger.of(context);
                              messenger.showSnackBar(SnackBar(content: Text('Checking ${f.name}…')));
                              log('range check ${f.name}…');
                              String result;
                              try {
                                result = await client.checkRange(client.permalink(t.id, f.id)).timeout(const Duration(seconds: 20));
                              } catch (e) {
                                result = 'failed: $e';
                              }
                              log('range check: $result');
                              messenger.hideCurrentSnackBar();
                              messenger.showSnackBar(SnackBar(content: Text('Range check: $result'), duration: const Duration(seconds: 8)));
                            },
                          )
                        : null,
                  ),
              ],
            ),
        ]),
      ),
    ]);
  }
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.url, required this.title});
  final String url;
  final String title;
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late final Player _player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
  late final VideoController _video = VideoController(_player);
  final List<StreamSubscription> _subs = [];
  Timer? _poll;
  String _info = '';
  List<String> _subtitle = const [];
  Duration _pos = Duration.zero, _dur = Duration.zero;
  final Stopwatch _startup = Stopwatch();

  NativePlayer get _native => _player.platform as NativePlayer;

  @override
  void initState() {
    super.initState();
    _subs.addAll([
      _player.stream.position.listen((p) => setState(() => _pos = p)),
      _player.stream.duration.listen((d) {
        if (d > Duration.zero && _startup.isRunning) {
          log('S1: file loaded after ${_startup.elapsedMilliseconds} ms, duration $d');
          _startup.stop();
          // Record decoder details once playback has settled (they're only on screen otherwise).
          Future.delayed(const Duration(seconds: 3), () async {
            if (!mounted) return;
            await _refreshInfo();
            log('S1 info: $_info');
          });
        }
        setState(() => _dur = d);
      }),
      _player.stream.subtitle.listen((s) => setState(() => _subtitle = s)),
      _player.stream.error.listen((e) => log('mpv error: $e')),
      _player.stream.log.listen((l) => log('mpv ${l.level} ${l.prefix}: ${l.text.trim()}')),
      _player.stream.buffering.listen((b) => log('buffering: $b')),
      _player.stream.tracks.listen((t) => log('tracks: audio=${t.audio.map((a) => '${a.id}:${a.language}').join(',')} '
          'subs=${t.subtitle.map((s) => '${s.id}:${s.language}:${s.title}').join(',')}')),
    ]);
    _open();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refreshInfo());
  }

  Future<void> _open() async {
    // Japanese audio and subtitles first, as on desktop.
    // Must wait for initialization: before that media_kit's mpv handle is nullptr and mpv crashes natively.
    await _native.setProperty('alang', 'ja,jpn,jp');
    await _native.setProperty('slang', 'ja,jpn,jp');
    // mpv's disk cache has no default writable folder on iOS ("Failed to create file cache").
    final tmp = await getTemporaryDirectory();
    await _native.setProperty('demuxer-cache-dir', tmp.path);
    if (!mounted) return;
    _startup.start();
    log('S1: opening ${widget.title}');
    await _player.open(Media(widget.url));
  }

  Future<void> _refreshInfo() async {
    try {
      final parts = <String>[];
      for (final name in ['hwdec-current', 'video-codec', 'video-params/pixelformat', 'width', 'height', 'audio-codec-name',
          'aid', 'sid', 'demuxer-cache-duration', 'cache-speed']) {
        if (!mounted) return;
        final v = await _native.getProperty(name);
        parts.add('$name=$v');
      }
      if (mounted) setState(() => _info = parts.join('  '));
    } catch (_) {}
  }

  Future<void> _screenshot() async {
    final sw = Stopwatch()..start();
    final jpg = await _player.screenshot(format: 'image/jpeg');
    if (jpg == null) {
      log('screenshot: null');
      return;
    }
    Spike.lastScreenshot = jpg;
    log('screenshot: ${jpg.length} B in ${sw.elapsedMilliseconds} ms (used by the Anki test card)');
  }

  /// S3b: cut the last 6 s from mpv's in-memory cache to a local file (no network), then read its audio with libav.
  Future<void> _clipTest() async {
    final end = _pos.inMilliseconds / 1000.0;
    final start = end - 6 < 0 ? 0.0 : end - 6;
    final tmp = await getTemporaryDirectory();
    final path = '${tmp.path}${Platform.pathSeparator}clip_${DateTime.now().millisecondsSinceEpoch}.mkv';
    log('S3b: dump-cache ${start.toStringAsFixed(2)}–${end.toStringAsFixed(2)} s');
    final sw = Stopwatch()..start();
    await _native.command(['dump-cache', start.toStringAsFixed(3), end.toStringAsFixed(3), path]);
    final dumpMs = sw.elapsedMilliseconds;
    final f = File(path);
    if (!await f.exists()) {
      log('S3b: dump-cache wrote no file after $dumpMs ms');
      return;
    }
    log('S3b: dump-cache wrote ${fmtSize(await f.length())} in $dumpMs ms');
    sw.reset();
    final r = await probeLibav(path, seekSeconds: -1, packets: 100000);
    log('S3b local probe (${sw.elapsedMilliseconds} ms total): ${r.replaceAll('\n', ' | ')}');
    await f.delete();
  }

  @override
  void dispose() {
    _poll?.cancel();
    log('S1: closing player');
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }

  String _fmt(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: Stack(children: [
              Video(controller: _video, controls: NoVideoControls, subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false)),
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Text(
                  _subtitle.where((s) => s.trim().isNotEmpty).join('\n'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 22, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
                ),
              ),
              Positioned(left: 4, top: 4, right: 4, child: Text(_info, style: const TextStyle(fontSize: 10, color: Colors.lightGreenAccent))),
            ]),
          ),
          Container(
            color: const Color(0xFF1E1F24),
            child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, children: [
              IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
              IconButton(icon: const Icon(Icons.replay_10), onPressed: () => _player.seek(_pos - const Duration(seconds: 10))),
              IconButton(icon: const Icon(Icons.play_arrow), onPressed: () => _player.playOrPause()),
              IconButton(icon: const Icon(Icons.forward_10), onPressed: () => _player.seek(_pos + const Duration(seconds: 10))),
              TextButton(
                onPressed: () async {
                  final sw = Stopwatch()..start();
                  final target = _dur * 0.5;
                  await _player.seek(target);
                  log('S1: seek to ${_fmt(target)} issued (${sw.elapsedMilliseconds} ms)');
                },
                child: const Text('Seek 50%'),
              ),
              IconButton(tooltip: 'Screenshot', icon: const Icon(Icons.photo_camera), onPressed: _screenshot),
              IconButton(tooltip: 'Clip test (last 6 s from cache)', icon: const Icon(Icons.content_cut), onPressed: _clipTest),
              Text('${_fmt(_pos)} / ${_fmt(_dur)}', style: const TextStyle(color: Colors.white70)),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- S2: AnkiMobile

class AnkiTab extends StatefulWidget {
  const AnkiTab({super.key});
  @override
  State<AnkiTab> createState() => _AnkiTabState();
}

class _AnkiTabState extends State<AnkiTab> {
  late final _deck = TextEditingController(text: Spike.settings.get('anki_deck', 'Japanese Mined Cards'));
  late final _type = TextEditingController(text: Spike.settings.get('anki_type', 'hiyou'));
  late final _imageExt = ValueNotifier(Spike.settings.get('anki_image_ext', 'jpg'));

  Future<Uint8List> _testPng() async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(const Rect.fromLTWH(0, 0, 640, 360), Paint()..color = const Color(0xFF466EBE));
    final pb = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 48, textAlign: TextAlign.center))
      ..pushStyle(ui.TextStyle(color: const Color(0xFFFFFFFF)))
      ..addText('Kagayaku S2\n${DateTime.now().toIso8601String().substring(11, 19)}');
    final para = pb.build()..layout(const ui.ParagraphConstraints(width: 640));
    c.drawParagraph(para, const Offset(0, 120));
    final img = await rec.endRecording().toImage(640, 360);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<void> _send() async {
    final server = Spike.server;
    if (server == null) {
      log('S2: media server not running');
      return;
    }
    await Spike.settings.set('anki_deck', _deck.text);
    await Spike.settings.set('anki_type', _type.text);
    final id = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    // A real frame if a video was screenshotted, else a generated image. The extension is what AnkiMobile checks.
    final shot = Spike.lastScreenshot;
    final String imgName;
    if (shot != null && _imageExt.value == 'jpg') {
      imgName = 'spike_$id.jpg';
      server.put(imgName, shot, 'image/jpeg');
    } else {
      imgName = 'spike_$id.png';
      server.put(imgName, await _testPng(), 'image/png');
    }
    final wavName = 'spike_${id}_w.wav';
    server.put(wavName, testChime(), 'audio/wav');

    final fields = {
      'Front target word': 'テスト',
      'Front sentence': 'これは<strong>テスト</strong>です ($id)',
      'Back translation': 'This is a test.',
      'Back explanation': '<p>テスト (てすと)</p><p>∙ test</p>',
      'Back-Image': server.url(imgName),
      'Back-audio': server.url(wavName),
      'Back-audio-example': server.url(wavName),
    };
    final q = <String, String>{
      'type': _type.text,
      'deck': _deck.text,
      for (final e in fields.entries) 'fld${e.key}': e.value,
      'tags': 'kagayaku_spike',
      'dupes': '1',
      'x-success': 'kagayaku://anki/added?id=$id',
    };
    final query = q.entries.map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}').join('&');
    final uri = Uri.parse('anki://x-callback-url/addnote?$query');
    log('S2: opening AnkiMobile for card $id (image $imgName)');
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    log('S2: launchUrl returned $ok');
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(12), children: [
      const Text('Adds one test card (tag kagayaku_spike) to AnkiMobile, with an image and audio that AnkiMobile has to '
          'download from this app on 127.0.0.1. Then check the Log tab for "media server: GET …" lines and the card in Anki. '
          'Try it once normally and once in airplane mode.'),
      const SizedBox(height: 12),
      TextField(controller: _deck, decoration: const InputDecoration(labelText: 'Deck')),
      TextField(controller: _type, decoration: const InputDecoration(labelText: 'Note type')),
      const SizedBox(height: 8),
      ValueListenableBuilder(
        valueListenable: _imageExt,
        builder: (context, v, _) => SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'jpg', label: Text('JPG (player screenshot)')),
            ButtonSegment(value: 'png', label: Text('PNG (generated)')),
          ],
          selected: {v},
          onSelectionChanged: (s) {
            _imageExt.value = s.first;
            Spike.settings.set('anki_image_ext', s.first);
          },
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(onPressed: _send, icon: const Icon(Icons.add), label: const Text('Send test card to AnkiMobile')),
      const SizedBox(height: 8),
      Text(Spike.lastScreenshot == null
          ? 'No player screenshot yet: take one in the player to test a real JPG frame.'
          : 'Player screenshot ready (${Spike.lastScreenshot!.length} B).'),
    ]);
  }
}

// ---------------------------------------------------------------- S3: libavformat over HTTP

class LibavTab extends StatefulWidget {
  const LibavTab({super.key});
  @override
  State<LibavTab> createState() => _LibavTabState();
}

class _LibavTabState extends State<LibavTab> {
  final _seek = TextEditingController(text: '600');
  bool _running = false;
  String _result = '';

  Future<void> _run({required bool symbolsOnly}) async {
    setState(() => (_running = true, _result = ''));
    final url = symbolsOnly ? '' : Spike.lastUrl;
    log('S3: probe ${symbolsOnly ? '(symbols only)' : 'seek=${_seek.text}s'}');
    final sw = Stopwatch()..start();
    String r;
    try {
      r = await probeLibav(url, seekSeconds: int.tryParse(_seek.text) ?? 600);
    } catch (e) {
      r = 'error: $e';
    }
    r = '$r\ntotal: ${sw.elapsedMilliseconds} ms';
    log('S3 result:\n$r');
    setState(() => (_running = false, _result = r));
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(12), children: [
      const Text('Calls media_kit\'s bundled FFmpeg from Dart. "Probe stream" opens the last TorBox file you played, '
          'seeks, and reads ~6 s of audio packets: this is what cutting a sentence clip will cost.'),
      const SizedBox(height: 8),
      Text(Spike.lastUrl.isEmpty ? 'No stream played yet (play one on the TorBox tab first).' : 'Stream: last played TorBox file'),
      TextField(controller: _seek, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seek to (seconds)')),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        OutlinedButton(onPressed: _running ? null : () => _run(symbolsOnly: true), child: const Text('Check symbols')),
        FilledButton(onPressed: _running || Spike.lastUrl.isEmpty ? null : () => _run(symbolsOnly: false), child: const Text('Probe stream')),
      ]),
      if (_running) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
      const SizedBox(height: 12),
      SelectableText(SpikeLog.redact(_result), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
    ]);
  }
}

// ---------------------------------------------------------------- Log

class LogTab extends StatelessWidget {
  const LogTab({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SpikeLog.instance,
      builder: (context, _) {
        final lines = SpikeLog.instance.lines;
        return Column(children: [
          Row(children: [
            TextButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('Copy log'),
              onPressed: () => Clipboard.setData(ClipboardData(text: lines.join('\n'))),
            ),
            const Spacer(),
            Text('${lines.length} lines  ', style: const TextStyle(color: Colors.white54)),
          ]),
          Expanded(
            child: ListView.builder(
              reverse: true,
              itemCount: lines.length,
              itemBuilder: (_, i) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                child: Text(lines[lines.length - 1 - i], style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
              ),
            ),
          ),
        ]);
      },
    );
  }
}
