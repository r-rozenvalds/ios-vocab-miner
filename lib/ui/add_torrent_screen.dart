// Adding torrents to TorBox from the phone: search Nyaa, paste a magnet link, or open one from Safari (Kagayaku
// handles magnet: links). Results TorBox already has cached are marked; those are ready to watch at once.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../core/subtitles/release.dart';
import '../spike/log.dart';
import '../torbox/client.dart';
import '../torbox/search.dart';
import 'episodes_screen.dart';

enum _Sort { seeders, newest, size }

class AddTorrentScreen extends StatefulWidget {
  const AddTorrentScreen({super.key, this.initialQuery = ''});
  final String initialQuery;
  @override
  State<AddTorrentScreen> createState() => _AddTorrentScreenState();
}

class _AddTorrentScreenState extends State<AddTorrentScreen> {
  final _services = AppServices.instance;
  final _nyaa = NyaaClient();
  late final _queryCtl = TextEditingController(text: widget.initialQuery);
  List<NyaaResult>? _results;
  Set<String>? _cached; // null: not checked (yet)
  bool _loading = false;
  String? _error;
  _Sort _sort = _Sort.seeders;
  bool _cachedOnly = false;
  ({String text, int? season, int? episode}) _wanted = (text: '', season: null, episode: null); // of these results
  int _searchId = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) _search();
  }

  @override
  void dispose() {
    _queryCtl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _queryCtl.text.trim();
    if (q.isEmpty) return;
    final id = ++_searchId;
    setState(() => (_loading = true, _error = null, _cached = null));
    try {
      final results = await _nyaa.searchEpisodes(
        q,
        category: _services.settings.nyaaCategory,
        trustedOnly: _services.settings.nyaaTrusted,
      );
      log('nyaa: "$q" → ${results.length} results');
      if (id != _searchId || !mounted) return;
      setState(() {
        _results = results;
        _wanted = parseSearchQuery(q);
      });
      final tb = _services.torbox;
      if (tb != null && results.isNotEmpty) {
        try {
          final cached = await tb.checkCached([for (final r in results) r.hash]);
          log('torbox: ${cached.length} of ${results.length} cached');
          if (id == _searchId && mounted) setState(() => _cached = cached);
        } catch (e) {
          log('torbox checkcached failed: $e');
        }
      }
    } catch (e) {
      log('nyaa search failed: $e');
      if (id == _searchId && mounted) setState(() => _error = 'Search failed: $e');
    } finally {
      if (id == _searchId && mounted) setState(() => _loading = false);
    }
  }

  List<NyaaResult> get _shown {
    final list = [
      for (final r in _results ?? const <NyaaResult>[])
        if (!_cachedOnly || (_cached?.contains(r.hash) ?? false)) r,
    ];
    final cached = _cached ?? const <String>{};
    int byCached(NyaaResult a, NyaaResult b) => (cached.contains(b.hash) ? 1 : 0) - (cached.contains(a.hash) ? 1 : 0);
    list.sort((a, b) {
      final c = byCached(a, b);
      if (c != 0) return c;
      return switch (_sort) {
        _Sort.seeders => b.seeders.compareTo(a.seeders),
        _Sort.newest => (b.published ?? DateTime(0)).compareTo(a.published ?? DateTime(0)),
        _Sort.size => b.size.compareTo(a.size),
      };
    });
    return list;
  }

  Future<void> _add(NyaaResult r) => confirmAddTorrent(
    context,
    magnet: r.magnet,
    hash: r.hash,
    name: r.title,
    size: r.size,
    wanted: _wanted,
    cached: _cached?.contains(r.hash),
  );

  Widget _tile(NyaaResult r) {
    final scheme = Theme.of(context).colorScheme;
    final cached = _cached?.contains(r.hash);
    return ListTile(
      leading: Icon(
        cached == true ? Icons.bolt : Icons.cloud_download_outlined,
        color: cached == true ? Colors.amber : scheme.outline,
      ),
      title: Text(r.title, maxLines: 3, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          fmtSize(r.size),
          '${r.seeders} seeders',
          if (r.published != null) _date(r.published!),
          r.category.replaceFirst('Anime - ', ''),
          if (r.trusted) 'trusted',
          if (r.remake) 'remake',
        ].join(' · '),
        style: TextStyle(color: r.trusted ? Colors.lightGreen.shade300 : null),
      ),
      onTap: () => _add(r),
    );
  }

  /// Results by show and season; each episode (and "Whole season") folds out into its releases.
  Widget _grouped(List<SearchGroup> groups) {
    final rows = <Widget>[];
    for (final g in groups) {
      final season = switch (g.season) {
        null => 'Several seasons',
        0 => 'Specials',
        final s => 'Season $s',
      };
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text('${g.title} · $season', style: Theme.of(context).textTheme.titleMedium),
        ),
      );
      for (final (episode, results) in g.episodes) {
        final ready = results.where((r) => _cached?.contains(r.hash) ?? false).length;
        final n = results.length;
        rows.add(
          ExpansionTile(
            key: PageStorageKey('$_searchId|${g.title}|${g.season}|$episode'),
            initiallyExpanded: _wanted.episode != null || (groups.length == 1 && g.episodes.length == 1),
            title: Text(
              episode != null
                  ? 'Episode $episode'
                  : g.season == null
                  ? 'Packs'
                  : 'Whole season, batches and movies',
            ),
            subtitle: Text('$n release${n == 1 ? '' : 's'}${ready > 0 ? ' · ⚡ $ready cached' : ''}'),
            children: [for (final r in results) _tile(r)],
          ),
        );
      }
    }
    return ListView.builder(itemCount: rows.length, itemBuilder: (_, i) => rows[i]);
  }

  String _date(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final settings = _services.settings;
    final shown = _shown;
    final groups = settings.searchGrouped ? groupResults(shown, season: _wanted.season, episode: _wanted.episode) : null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add to TorBox'),
        actions: [
          TextButton.icon(
            onPressed: () => pasteMagnet(context),
            icon: const Icon(Icons.link),
            label: const Text('Magnet link'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextField(
              controller: _queryCtl,
              autofocus: widget.initialQuery.isEmpty,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: 'Search Nyaa, e.g. frieren s2e5',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: _search),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                for (final c in nyaaCategories)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(c.label),
                      selected: settings.nyaaCategory == c.id,
                      onSelected: (_) {
                        setState(() => settings.nyaaCategory = c.id);
                        _search();
                      },
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FilterChip(
                    label: const Text('By episode'),
                    selected: settings.searchGrouped,
                    onSelected: (v) => setState(() => settings.searchGrouped = v),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FilterChip(
                    label: const Text('Trusted'),
                    selected: settings.nyaaTrusted,
                    onSelected: (v) {
                      setState(() => settings.nyaaTrusted = v);
                      _search();
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FilterChip(
                    avatar: const Icon(Icons.bolt, size: 18),
                    label: const Text('Cached'),
                    selected: _cachedOnly,
                    onSelected: (v) => setState(() => _cachedOnly = v),
                  ),
                ),
                PopupMenuButton<_Sort>(
                  tooltip: 'Sort',
                  initialValue: _sort,
                  onSelected: (v) => setState(() => _sort = v),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: _Sort.seeders, child: Text('Most seeders')),
                    PopupMenuItem(value: _Sort.newest, child: Text('Newest')),
                    PopupMenuItem(value: _Sort.size, child: Text('Largest')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.sort, size: 18),
                        const SizedBox(width: 4),
                        Text(switch (_sort) {
                          _Sort.seeders => 'Seeders',
                          _Sort.newest => 'Newest',
                          _Sort.size => 'Size',
                        }),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : _results == null
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Search Nyaa for a show, or add a magnet link.\n'
                        'Results TorBox already has cached (⚡) are ready to watch at once.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : (groups?.isEmpty ?? shown.isEmpty)
                ? Center(child: Text(_cachedOnly ? 'Nothing cached on TorBox' : 'No results'))
                : groups != null
                ? _grouped(groups)
                : ListView.separated(
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) => _tile(shown[i]),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Asks for a magnet link (pre-filled from the clipboard when it holds one), then [confirmAddTorrent].
Future<bool> pasteMagnet(BuildContext context) async {
  final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
  if (!context.mounted) return false;
  final ctl = TextEditingController(text: parseMagnet(clip)?.magnet ?? '');
  final text = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Add a magnet link'),
      content: TextField(
        controller: ctl,
        autofocus: true,
        maxLines: 3,
        minLines: 1,
        decoration: const InputDecoration(hintText: 'magnet:?xt=urn:btih:… or the info hash'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Next')),
      ],
    ),
  );
  if (text == null || !context.mounted) return false;
  final m = parseMagnet(text);
  if (m == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That isn\'t a magnet link')));
    return false;
  }
  return confirmAddTorrent(context, magnet: m.magnet, hash: m.hash, name: m.name);
}

/// Shows the torrent (name, size, whether TorBox has it cached) and adds it on confirmation. True when added.
Future<bool> confirmAddTorrent(
  BuildContext context, {
  required String magnet,
  required String hash,
  String name = '',
  int? size,
  bool? cached,
  ({String text, int? season, int? episode})? wanted,
}) async {
  final tb = AppServices.instance.torbox;
  if (tb == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Add your TorBox API key first')));
    return false;
  }
  final cachedFuture = cached != null
      ? Future.value(cached)
      : tb.checkCached([hash]).then((s) => s.contains(hash)).catchError((Object e) {
          log('torbox checkcached failed: $e');
          return false;
        });
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Add to TorBox?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name.isEmpty ? hash : name, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (size != null && size > 0) ...[const SizedBox(height: 6), Text(fmtSize(size))],
          const SizedBox(height: 10),
          FutureBuilder<bool>(
            future: cachedFuture,
            builder: (ctx, snap) => !snap.hasData
                ? const Text('Checking TorBox…')
                : snap.data!
                ? const Row(
                    children: [
                      Icon(Icons.bolt, color: Colors.amber, size: 18),
                      SizedBox(width: 6),
                      Expanded(child: Text('Cached on TorBox: ready to watch at once')),
                    ],
                  )
                : const Text(
                    'Not cached: TorBox downloads it first, which depends on the seeders. It shows up in '
                    'your library when finished.',
                  ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  try {
    final id = await tb.addMagnet(magnet);
    log('torbox: added $hash as torrent $id');
    final isCached = await cachedFuture;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          isCached ? 'Added to TorBox. Getting its episodes…' : 'Added. TorBox is downloading it.',
        ),
      ),
    );
    if (isCached && id != null) _offerEpisodes(tb, id, messenger, navigator, wanted?.season);
    return true;
  } catch (e) {
    log('torbox add failed: $e');
    messenger.showSnackBar(SnackBar(content: Text('$e')));
    return false;
  }
}

/// After adding a cached torrent: waits until TorBox lists its files, then offers to open its episodes.
Future<void> _offerEpisodes(
  TorboxClient tb,
  int id,
  ScaffoldMessengerState messenger,
  NavigatorState navigator,
  int? season,
) async {
  try {
    for (var i = 0; i < 6; i++) {
      await Future.delayed(const Duration(seconds: 2));
      final torrents = await tb.myList(bypassCache: true);
      if (!torrents.any((t) => t.id == id && t.ready)) continue;
      final shows = buildLibrary(torrents);
      AppServices.instance.shows.value = shows;
      final show = shows.where((s) => s.episodes.any((e) => e.torrent.id == id)).firstOrNull;
      if (show == null || !messenger.mounted) return;
      final eps = show.episodes.where((e) => e.torrent.id == id).toList();
      log('torbox: torrent $id is ready: ${eps.length} episodes of ${show.title}');
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('${show.title} is ready: ${eps.length == 1 ? eps.first.title : '${eps.length} episodes'}'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () {
              if (!navigator.mounted) return;
              final has = season != null && eps.any((e) => e.season == season);
              navigator.push(
                MaterialPageRoute(
                  builder: (_) => EpisodesScreen(show: show, season: has ? season : eps.first.season),
                ),
              );
            },
          ),
        ),
      );
      return;
    }
    log('torbox: torrent $id not ready after 12 s');
  } catch (e) {
    log('torbox: waiting for torrent $id: $e');
  }
}
