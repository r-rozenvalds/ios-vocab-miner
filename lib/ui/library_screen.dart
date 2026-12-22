// The TorBox library: shows (torrents with video) -> episodes -> player.
import 'package:material_ui/material_ui.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../app/settings.dart';
import '../spike/log.dart';
import '../spike/spike_ui.dart';
import '../torbox/client.dart';
import '../torbox/search.dart';
import 'add_torrent_screen.dart';
import 'anki_queue.dart';
import 'downloads_ui.dart';
import 'history_screen.dart';
import 'home_view.dart';
import 'player_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _services = AppServices.instance;
  List<Show>? _shows;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    playerClosed.addListener(_refresh); // re-sort by last played, update "Continue watching"
    _services.incomingMagnet.addListener(_onMagnet);
    if (_services.torbox != null) _load();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onMagnet()); // opened from a magnet link
  }

  /// A magnet link opened from Safari or another app: offer to add it to TorBox.
  Future<void> _onMagnet() async {
    final link = _services.incomingMagnet.value;
    if (link == null || !mounted) return;
    _services.incomingMagnet.value = null;
    final m = parseMagnet(link);
    if (m == null) return;
    if (await confirmAddTorrent(context, magnet: m.magnet, hash: m.hash, name: m.name)) _load(bypass: true);
  }

  Future<void> _openAdd() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddTorrentScreen()));
    if (mounted && _services.torbox != null) _load(bypass: true);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    playerClosed.removeListener(_refresh);
    _services.incomingMagnet.removeListener(_onMagnet);
    super.dispose();
  }

  Future<void> _load({bool bypass = false}) async {
    final client = _services.torbox;
    if (client == null) return;
    setState(() => (_loading = true, _error = null));
    try {
      final torrents = await client.myList(bypassCache: bypass);
      final shows = buildLibrary(torrents);
      log('library: ${torrents.length} torrents, ${shows.length} with video');
      _services.shows.value = shows;
      if (mounted) setState(() => _shows = shows);
    } catch (e) {
      log('library error: $e');
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _editKey() async {
    final ctl = TextEditingController(text: _services.settings.torboxKey);
    final key = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('TorBox API key'),
        content: TextField(
          controller: ctl,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(helperText: 'torbox.app → Settings → API'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (key == null) return;
    _services.settings.torboxKey = key;
    setState(() => _shows = null);
    _load(bypass: true);
  }

  @override
  Widget build(BuildContext context) {
    final hasKey = _services.settings.torboxKey.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kagayaku'),
        actions: [
          const AnkiQueueButton(),
          if (hasKey) IconButton(tooltip: 'Add torrent', icon: const Icon(Icons.add), onPressed: _openAdd),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _loading ? null : () => _load(bypass: true)),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'key') _editKey();
              if (v == 'anki') editAnkiSettings(context);
              if (v == 'known') editKnownWords(context);
              if (v == 'history') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HistoryScreen()));
              if (v == 'downloads') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DownloadsScreen()));
              if (v == 'diag') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsScreen()));
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'history', child: Text('Mining history')),
              PopupMenuItem(value: 'downloads', child: Text('Downloads')),
              PopupMenuItem(value: 'key', child: Text('TorBox API key')),
              PopupMenuItem(value: 'anki', child: Text('Anki deck and note type')),
              PopupMenuItem(value: 'known', child: Text('Known words')),
              PopupMenuItem(value: 'diag', child: Text('Diagnostics')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        const _DictionaryBanner(),
        if (_loading) const LinearProgressIndicator(),
        if (_services.torbox?.offlineSince case final since? when _shows != null)
          Container(
            width: double.infinity,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text('Offline · library saved ${_ago(since)}. Downloaded episodes play; pull to retry.'),
          ),
        Expanded(
          child: !hasKey
              ? _Empty(
                  icon: Icons.key,
                  text: 'Add your TorBox API key to see your library.',
                  action: FilledButton(onPressed: _editKey, child: const Text('Add API key')),
                )
              : _error != null && _shows == null
                  ? _Empty(
                      icon: Icons.cloud_off,
                      text: _error!,
                      action: OutlinedButton(onPressed: () => _load(bypass: true), child: const Text('Try again')),
                    )
                  : _shows == null
                      ? const SizedBox.shrink()
                      : _shows!.isEmpty
                          ? const _Empty(icon: Icons.movie_outlined, text: 'No finished torrents with video yet.')
                          : HomeView(
                              shows: sortByLastPlayed(_shows!, _services.settings),
                              onRefresh: () => _load(bypass: true),
                              onOpenShow: (s) => Navigator.of(context)
                                  .push(MaterialPageRoute(builder: (_) => EpisodesScreen(show: s)))
                                  .then((_) => _refresh()),
                            ),
        ),
      ]),
    );
  }
}

class EpisodesScreen extends StatefulWidget {
  const EpisodesScreen({super.key, required this.show});
  final Show show;
  @override
  State<EpisodesScreen> createState() => _EpisodesScreenState();
}

class _EpisodesScreenState extends State<EpisodesScreen> {
  void _refresh() => setState(() {});

  @override
  void initState() {
    super.initState();
    playerClosed.addListener(_refresh); // progress bars, after the player (maybe a later episode) closes
  }

  @override
  void dispose() {
    playerClosed.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppServices.instance.settings;
    final eps = widget.show.episodes;
    return Scaffold(
      appBar: AppBar(title: Text(widget.show.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: Column(children: [
        const _DictionaryBanner(),
        Expanded(
          child: ListView.separated(
            itemCount: eps.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final e = eps[i];
              final st = settings.episode(episodeKey(e.torrent.id, e.file.id));
              final pos = (st['pos'] as int?) ?? 0, dur = (st['dur'] as int?) ?? 0;
              final progress = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
              final jaSubs = e.japaneseCandidates.isNotEmpty;
              final cov = st['cov'] as Map?;
              final thumb = AppServices.instance.art.thumb(e);
              return ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 96,
                    height: 54,
                    child: thumb != null
                        ? Image.file(thumb, fit: BoxFit.cover, cacheWidth: 240)
                        : ColoredBox(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            child: Center(
                              child: Text(e.number != null ? '${e.number}' : '▶',
                                  style: Theme.of(context).textTheme.titleMedium),
                            ),
                          ),
                  ),
                ),
                title: Row(children: [
                  Text(e.title),
                  if (jaSubs)
                    const Padding(
                      padding: EdgeInsets.only(left: 6),
                      child: Tooltip(message: 'Subtitle file in the torrent', child: Icon(Icons.subtitles, size: 18)),
                    ),
                ]),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${e.file.name} · ${fmtSize(e.file.size)}', maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (cov != null)
                    Text('Known ${cov['pct']}% · ${cov['unknown']} unknown words · ${cov['i1']} i+1 lines',
                        style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                  DownloadStatusLine(episode: e),
                  if (progress > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: LinearProgressIndicator(value: progress, minHeight: 3),
                    ),
                ]),
                trailing: DownloadButton(episode: e),
                onTap: () async {
                  if (!await confirmStream(context, e) || !context.mounted) return;
                  Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => PlayerScreen(episode: e, showTitle: widget.show.title, episodes: eps, index: i)));
                },
              );
            },
          ),
        ),
      ]),
    );
  }
}

/// Shows "Unpacking the dictionary…" (or an error) until the dictionary is ready.
class _DictionaryBanner extends StatelessWidget {
  const _DictionaryBanner();
  @override
  Widget build(BuildContext context) {
    final s = AppServices.instance;
    return ValueListenableBuilder(
      valueListenable: s.dictionaryStatus,
      builder: (context, status, _) => status.isEmpty
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.secondaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(children: [
                if (s.dictionary.value == null && !status.contains('failed') && !status.contains('no dictionary'))
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                Expanded(child: Text(status)),
              ]),
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ]),
        ),
      );
}

/// The known-words snapshot: where it's downloaded from, its state, and the colouring switch.
Future<void> editKnownWords(BuildContext context) async {
  final s = AppServices.instance;
  final ctl = TextEditingController(text: s.settings.knownWordsUrl);
  var highlight = s.settings.highlightUnknown;
  var busy = false;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('Known words'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Run tools/publish_known.py on the PC (it reads the desktop app\'s Anki words) and paste the '
                'URL it prints. Unknown words are then coloured orange, words mined here purple, Anki new and '
                'learning cards underlined blue and yellow.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              decoration: const InputDecoration(labelText: 'known_words.json URL'),
              keyboardType: TextInputType.url,
              autocorrect: false,
            ),
            const SizedBox(height: 8),
            ListenableBuilder(listenable: s.known, builder: (_, _) => Text(s.known.status.isEmpty ? 'No list yet' : s.known.status)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Colour unknown words'),
              value: highlight,
              onChanged: (v) => setLocal(() => highlight = v),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    s.settings.knownWordsUrl = ctl.text;
                    s.settings.highlightUnknown = highlight;
                    setLocal(() => busy = true);
                    await s.known.refresh();
                    if (ctx.mounted) setLocal(() => busy = false);
                  },
            child: Text(busy ? 'Downloading…' : 'Save and download'),
          ),
        ],
      ),
    ),
  );
  s.settings.highlightUnknown = highlight;
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}
