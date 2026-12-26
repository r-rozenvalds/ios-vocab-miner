// The TorBox library: shows (torrents with video) -> episodes -> player.
import 'package:material_ui/material_ui.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../spike/log.dart';
import '../spike/spike_ui.dart';
import '../torbox/search.dart';
import 'add_torrent_screen.dart';
import 'anki_queue.dart';
import 'downloads_ui.dart';
import 'history_screen.dart';
import 'home_view.dart';
import 'player_screen.dart';
import 'episodes_screen.dart';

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
    _services.shows.addListener(_onShows); // also reloaded after adding a torrent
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

  void _onShows() {
    if (mounted) setState(() => _shows = _services.shows.value);
  }

  @override
  void dispose() {
    playerClosed.removeListener(_refresh);
    _services.shows.removeListener(_onShows);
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
      log('library: ${torrents.length} torrents, ${shows.length} shows');
      _services.shows.value = shows;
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
        const DictionaryBanner(),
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
                              onChanged: _refresh,
                              onOpenShow: (s) => Navigator.of(context)
                                  .push(MaterialPageRoute(builder: (_) => EpisodesScreen(show: s)))
                                  .then((_) => _refresh()),
                            ),
        ),
      ]),
    );
  }
}

/// Shows "Unpacking the dictionary…" (or an error) until the dictionary is ready.
class DictionaryBanner extends StatelessWidget {
  const DictionaryBanner({super.key});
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
