// The library home: "Continue watching" (frames from where you stopped) and every show as a poster, the shows you
// played most recently first.
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app/library.dart';
import '../app/services.dart';
import '../app/settings.dart';
import 'downloads_ui.dart';
import 'player_screen.dart';

/// When an episode of [s] was last open in the player (ms since epoch), 0 if never.
int lastPlayed(Show s, AppSettings settings) =>
    s.episodes.fold(0, (best, e) => playedAt(e, settings) > best ? playedAt(e, settings) : best);

/// The release of [g] to play: the one played last, else a downloaded one, else the best.
Episode releaseToPlay(EpisodeGroup g) {
  final s = AppServices.instance;
  return g.best(played: (e) => playedAt(e, s.settings), downloaded: (e) => s.downloads.localPath(e) != null);
}

/// Played shows first (most recent first), then the rest in TorBox order (newest torrents first).
List<Show> sortByLastPlayed(List<Show> shows, AppSettings settings) {
  final played = {for (final s in shows) s: lastPlayed(s, settings)};
  final order = {for (var i = 0; i < shows.length; i++) shows[i]: i};
  return [...shows]..sort((a, b) {
      final pa = played[a]!, pb = played[b]!;
      if (pa != pb) return pb.compareTo(pa);
      return order[a]!.compareTo(order[b]!);
    });
}

class _Continue {
  _Continue(this.show, this.episode, this.label, this.progress, {this.previous});
  final Show show;
  final Episode episode;
  final String label;
  final double progress;
  final Episode? previous; // the finished one before it, for the picture
}

/// The episode to continue in each recently played show: the last one opened, or the next one if that was finished.
List<_Continue> _continueList(List<Show> shows, AppSettings settings) {
  final out = <_Continue>[];
  for (final s in shows) {
    Episode? last;
    var lastT = 0;
    for (final e in s.episodes) {
      final t = playedAt(e, settings);
      if (t > lastT) (last, lastT) = (e, t);
    }
    if (last == null || hiddenFromContinue(last, settings)) continue;
    final st = settings.episode(episodeKey(last.torrent.id, last.file.id));
    final pos = (st['pos'] as int?) ?? 0, dur = (st['dur'] as int?) ?? 0;
    final finished = dur > 0 && dur - pos < 120000;
    if (finished) {
      final list = s.playlist(last, downloaded: (e) => AppServices.instance.downloads.localPath(e) != null);
      final i = list.indexOf(last) + 1;
      if (i >= list.length) continue; // watched the last one
      out.add(_Continue(s, list[i], 'Up next · ${list[i].title}', 0, previous: last));
    } else {
      final left = dur > 0 ? ((dur - pos) / 60000).ceil() : 0;
      out.add(_Continue(s, last, '${last.title}${left > 0 ? ' · $left min left' : ''}', dur > 0 ? pos / dur : 0));
    }
    if (out.length >= 12) break;
  }
  return out;
}

Future<void> openEpisode(BuildContext context, Show s, Episode e, {int? startMs}) async {
  if (!await confirmStream(context, e) || !context.mounted) return;
  final list = s.playlist(e, downloaded: (x) => AppServices.instance.downloads.localPath(x) != null);
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => PlayerScreen(episode: e, showTitle: s.title, episodes: list, index: list.indexOf(e), startMs: startMs),
  ));
}

class HomeView extends StatelessWidget {
  const HomeView({super.key, required this.shows, required this.onRefresh, required this.onOpenShow, required this.onChanged});
  final List<Show> shows; // already sorted
  final Future<void> Function() onRefresh;
  final void Function(Show) onOpenShow;
  final VoidCallback onChanged; // rebuild: "Continue watching" was edited

  void _remove(BuildContext context, _Continue item) {
    final settings = AppServices.instance.settings;
    final last = item.previous ?? item.episode;
    setHiddenFromContinue(last, true, settings);
    onChanged();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Removed ${item.show.title} from Continue watching'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            setHiddenFromContinue(last, false, settings);
            onChanged();
          },
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppServices.instance.settings;
    final cont = _continueList(shows, settings);
    final width = MediaQuery.sizeOf(context).width;
    final columns = (width / 130).floor().clamp(3, 8);
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: CustomScrollView(slivers: [
        if (cont.isNotEmpty) ...[
          const SliverToBoxAdapter(child: _Heading('Continue watching')),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 168,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: cont.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, i) => _ContinueCard(item: cont[i], onRemove: () => _remove(context, cont[i])),
              ),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: _Heading('Library')),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
              childAspectRatio: 0.52,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, i) => _ShowPoster(show: shows[i], onTap: () => onOpenShow(shows[i])),
              childCount: shows.length,
            ),
          ),
        ),
      ]),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
        child: Text(text, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
      );
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.item, required this.onRemove});
  final _Continue item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final art = AppServices.instance.art;
    return SizedBox(
      width: 220,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openEpisode(context, item.show, item.episode),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(fit: StackFit.expand, children: [
                ListenableBuilder(
                  listenable: art,
                  builder: (context, _) {
                    // The frame where you stopped; for "Up next", that episode's frame if any, else the cover.
                    final f = art.thumb(item.episode) ?? (item.previous != null ? art.thumb(item.previous!) : null);
                    return f != null ? Image.file(f, fit: BoxFit.cover, cacheWidth: 480) : CoverImage(show: item.show);
                  },
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                          begin: Alignment.center, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0x99000000)]),
                    ),
                  ),
                ),
                const Center(child: Icon(Icons.play_circle_fill, size: 44, color: Color(0xDDFFFFFF))),
                Positioned(
                  top: 0,
                  right: 0,
                  child: IconButton(
                    tooltip: 'Remove from Continue watching',
                    onPressed: onRemove,
                    icon: const DecoratedBox(
                      decoration: BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
                      child: Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 18, color: Colors.white)),
                    ),
                  ),
                ),
                if (item.progress > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(value: item.progress, minHeight: 4, backgroundColor: const Color(0x55FFFFFF)),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.show.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
    );
  }
}

class _ShowPoster extends StatelessWidget {
  const _ShowPoster({required this.show, required this.onTap});
  final Show show;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dl = AppServices.instance.downloads;
    final downloaded = show.episodes.where((e) => dl.localPath(e) != null).length;
    final n = show.groups.length;
    final seasons = show.seasons.where((s) => s != 0).length;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Stack(fit: StackFit.expand, children: [
              CoverImage(show: show),
              if (downloaded > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: const Color(0xCC1B5E20), borderRadius: BorderRadius.circular(8)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.download_done, size: 13, color: Colors.white),
                      const SizedBox(width: 2),
                      Text('$downloaded', style: const TextStyle(color: Colors.white, fontSize: 12)),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        Text(show.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, height: 1.2)),
        Text('${seasons > 1 ? '$seasons seasons · ' : ''}$n episode${n == 1 ? '' : 's'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}

/// The show's cover (AniList, cached), or a coloured tile with its initials while there's none.
class CoverImage extends StatefulWidget {
  const CoverImage({super.key, required this.show});
  final Show show;
  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  File? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CoverImage old) {
    super.didUpdateWidget(old);
    if (old.show.torrent.id != widget.show.torrent.id) {
      _file = null;
      _load();
    }
  }

  Future<void> _load() async {
    final id = widget.show.torrent.id;
    final f = await AppServices.instance.art.cover(widget.show);
    if (mounted && f != null && id == widget.show.torrent.id) setState(() => _file = f);
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    if (f != null) return Image.file(f, fit: BoxFit.cover, cacheWidth: 300);
    final hue = (widget.show.title.hashCode % 360).abs().toDouble();
    final words = widget.show.title.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(2);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [HSLColor.fromAHSL(1, hue, 0.45, 0.42).toColor(), HSLColor.fromAHSL(1, (hue + 40) % 360, 0.5, 0.25).toColor()],
        ),
      ),
      alignment: Alignment.center,
      child: Text(words.map((w) => w.characters.first.toUpperCase()).join(),
          style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
    );
  }
}
