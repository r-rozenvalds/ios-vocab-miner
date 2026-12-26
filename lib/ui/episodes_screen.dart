// A show's episodes by season. An episode that's in several torrents is one row; its releases are a tap away.
import 'package:material_ui/material_ui.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../app/settings.dart';
import '../torbox/client.dart';
import 'downloads_ui.dart';
import 'home_view.dart';
import 'library_screen.dart' show DictionaryBanner;
import 'player_screen.dart' show playerClosed;

class EpisodesScreen extends StatefulWidget {
  const EpisodesScreen({super.key, required this.show, this.season});
  final Show show;
  final int? season; // shown first; default: the season played last
  @override
  State<EpisodesScreen> createState() => _EpisodesScreenState();
}

class _EpisodesScreenState extends State<EpisodesScreen> {
  late int _season = _initialSeason();

  int _initialSeason() {
    final show = widget.show;
    if (widget.season case final s? when show.seasons.contains(s)) return s;
    final settings = AppServices.instance.settings;
    var best = show.seasons.first, bestT = 0;
    for (final e in show.episodes) {
      final t = playedAt(e, settings);
      if (t > bestT) (best, bestT) = (e.season, t);
    }
    return best;
  }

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

  Future<void> _chooseRelease(EpisodeGroup g) async {
    final current = releaseToPlay(g);
    final e = await showModalBottomSheet<Episode>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text('${g.title} · ${g.releases.length} releases', style: const TextStyle(fontWeight: FontWeight.bold))),
          for (final e in g.releases)
            ListTile(
              leading: Icon(e == current ? Icons.play_circle : Icons.play_circle_outline),
              title: Text(e.file.name, maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${fmtSize(e.file.size)}${e.japaneseCandidates.isNotEmpty ? ' · subtitle file' : ''}'),
                DownloadStatusLine(episode: e),
              ]),
              trailing: DownloadButton(episode: e),
              onTap: () => Navigator.pop(ctx, e),
            ),
        ]),
      ),
    );
    if (e != null && mounted) await openEpisode(context, widget.show, e);
  }

  @override
  Widget build(BuildContext context) {
    final show = widget.show;
    final groups = [for (final g in show.groups) if (g.season == _season) g];
    return Scaffold(
      appBar: AppBar(title: Text(show.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: Column(children: [
        const DictionaryBanner(),
        if (show.seasons.length > 1)
          SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(children: [
                for (final s in show.seasons)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(s == 0 ? 'Specials' : 'Season $s'),
                      selected: s == _season,
                      onSelected: (_) => setState(() => _season = s),
                    ),
                  ),
              ]),
            ),
          ),
        Expanded(
          child: ListView.separated(
            key: ValueKey(_season),
            itemCount: groups.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) => _row(groups[i]),
          ),
        ),
      ]),
    );
  }

  Widget _row(EpisodeGroup g) {
    final services = AppServices.instance;
    final scheme = Theme.of(context).colorScheme;
    final e = releaseToPlay(g);
    final st = services.settings.episode(episodeKey(e.torrent.id, e.file.id));
    final pos = (st['pos'] as int?) ?? 0, dur = (st['dur'] as int?) ?? 0;
    final progress = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;
    final cov = st['cov'] as Map?;
    final thumb = services.art.thumb(e);
    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 96,
          height: 54,
          child: thumb != null
              ? Image.file(thumb, fit: BoxFit.cover, cacheWidth: 240)
              : ColoredBox(
                  color: scheme.surfaceContainerHighest,
                  child: Center(
                    child: Text(e.number != null ? '${e.number}' : '▶', style: Theme.of(context).textTheme.titleMedium),
                  ),
                ),
        ),
      ),
      title: Row(children: [
        Flexible(child: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis)),
        if (e.japaneseCandidates.isNotEmpty)
          const Padding(
            padding: EdgeInsets.only(left: 6),
            child: Tooltip(message: 'Subtitle file in the torrent', child: Icon(Icons.subtitles, size: 18)),
          ),
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${e.file.name} · ${fmtSize(e.file.size)}', maxLines: 2, overflow: TextOverflow.ellipsis),
        if (cov != null)
          Text('Known ${cov['pct']}% · ${cov['unknown']} unknown words · ${cov['i1']} i+1 lines',
              style: TextStyle(color: scheme.primary)),
        DownloadStatusLine(episode: e),
        if (progress > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: LinearProgressIndicator(value: progress, minHeight: 3),
          ),
        if (g.releases.length > 1)
          ActionChip(
            avatar: const Icon(Icons.layers_outlined, size: 18),
            label: Text('${g.releases.length} releases'),
            visualDensity: VisualDensity.compact,
            onPressed: () => _chooseRelease(g),
          ),
      ]),
      trailing: DownloadButton(episode: e),
      onTap: () => openEpisode(context, widget.show, e),
    );
  }
}
