// Turns the TorBox torrent list into shows → seasons → episodes, with each episode's releases (the same episode can be
// in several torrents) and their subtitle files.
import '../core/subtitles/episodes.dart';
import '../core/subtitles/parser.dart';
import '../core/subtitles/release.dart';
import '../torbox/client.dart';
import 'settings.dart';

/// One video file: a release of an episode.
class Episode {
  Episode(this.torrent, this.file, this.number, this.subtitles, {this.season = 1, this.showKey = '', this.multiSeason = false});
  final TorboxTorrent torrent;
  final TorboxFile file;
  final int? number;
  final List<(TorboxFile, SubtitleCandidate)> subtitles; // best match first
  final int season; // 0: specials; 1 when nothing says otherwise
  final String showKey;
  final bool multiSeason; // its torrent holds several seasons

  String get title => switch ((season, number)) {
        (_, null) => fileStem(file.name),
        (0, final n) => 'Special $n',
        (1, final n) => 'Episode $n',
        (final s, final n) => 'S$s · Episode $n',
      };

  /// Subtitle files likely to be Japanese first, then unknown-language ones (checked after download).
  List<TorboxFile> get japaneseCandidates => [
        for (final s in subtitles) if (s.$2.language == 'ja') s.$1,
        for (final s in subtitles) if (s.$2.language == '') s.$1,
      ];

  List<TorboxFile> get englishCandidates => [for (final s in subtitles) if (s.$2.language == 'en') s.$1];
}

/// An episode with all its releases in the library.
class EpisodeGroup {
  EpisodeGroup(this.season, this.number, this.releases);
  final int season;
  final int? number;
  final List<Episode> releases;
  String get title => releases.first.title;

  /// The release to play. Next to [near] (previous/next episode): from the same torrent, else the same group. Otherwise
  /// the one played last, else a downloaded one, else one with Japanese subtitle files, else 1080p.
  Episode best({Episode? near, int Function(Episode)? played, bool Function(Episode)? downloaded}) {
    int score(Episode e) {
      var s = (downloaded?.call(e) ?? false) ? 32 : 0;
      if (near != null) {
        if (e.torrent.id == near.torrent.id) s += 16;
        final g = releaseGroup(e.file.name);
        if (g.isNotEmpty && g == releaseGroup(near.file.name)) s += 8;
        if (resolution(e.file.name) == resolution(near.file.name)) s += 4;
      }
      if (e.japaneseCandidates.isNotEmpty) s += 2;
      if (resolution(e.file.name) == '1080p') s += 1;
      return s;
    }

    var out = releases.first;
    var outPlayed = near == null ? (played?.call(out) ?? 0) : 0;
    for (final e in releases.skip(1)) {
      final p = near == null ? (played?.call(e) ?? 0) : 0;
      if (p > outPlayed || (p == outPlayed && score(e) > score(out))) (out, outPlayed) = (e, p);
    }
    return out;
  }
}

class Show {
  Show(this.torrent, this.title, this.episodes);
  final TorboxTorrent torrent; // the first one added; identifies the show's cover
  final String title;
  final List<Episode> episodes; // every release, in season and episode order

  late final List<EpisodeGroup> groups = _group(episodes);

  /// In order, specials last.
  late final List<int> seasons = {for (final g in groups) g.season}.toList();

  bool has(int? torrentId, int? fileId) => find(torrentId, fileId) != null;
  Episode? find(int? torrentId, int? fileId) =>
      episodes.where((e) => e.torrent.id == torrentId && e.file.id == fileId).firstOrNull;

  /// One release of every episode, for previous/next around [e].
  List<Episode> playlist(Episode e, {bool Function(Episode)? downloaded}) =>
      [for (final g in groups) g.releases.contains(e) ? e : g.best(near: e, downloaded: downloaded)];

  static List<EpisodeGroup> _group(List<Episode> eps) {
    final out = <EpisodeGroup>[];
    for (final e in eps) {
      // Unnumbered files (movies, extras) are never the same episode.
      if (e.number != null && out.isNotEmpty && out.last.season == e.season && out.last.number == e.number) {
        out.last.releases.add(e);
      } else {
        out.add(EpisodeGroup(e.season, e.number, [e]));
      }
    }
    return out;
  }
}

/// When [e] was last open in the player (ms since epoch), 0 if never.
int playedAt(Episode e, AppSettings settings) =>
    (settings.episode(episodeKey(e.torrent.id, e.file.id))['played'] as int?) ?? 0;

/// Removed from "Continue watching" by the user, and not played since. [e] is the show's last played episode.
bool hiddenFromContinue(Episode e, AppSettings settings) {
  final hidden = settings.episode(episodeKey(e.torrent.id, e.file.id))['cont_hidden'] as int?;
  return hidden != null && playedAt(e, settings) <= hidden;
}

/// Removes [e]'s show from "Continue watching" (or puts it back). The position and the torrent stay.
void setHiddenFromContinue(Episode e, bool hidden, AppSettings settings) {
  final key = episodeKey(e.torrent.id, e.file.id);
  final st = settings.episode(key);
  if (hidden) {
    st['cont_hidden'] = DateTime.now().millisecondsSinceEpoch;
  } else {
    st.remove('cont_hidden');
  }
  settings.setEpisode(key, st);
}

/// The Jimaku entry chosen for this season (entries are per season), else the one chosen for its torrent.
int? jimakuEntryOf(Episode e, AppSettings settings) =>
    settings.jimakuSeasonEntry(_seasonKey(e)) ?? (e.multiSeason ? null : settings.jimakuEntryFor(e.torrent.id));

void rememberJimakuEntry(Episode e, int entryId, AppSettings settings) {
  if (e.showKey.isNotEmpty) settings.setJimakuSeasonEntry(_seasonKey(e), entryId);
  if (!e.multiSeason) settings.setJimakuEntry(e.torrent.id, entryId);
}

String _seasonKey(Episode e) => '${e.showKey}|${e.season}';

final _sample = RegExp(r'(^|[\W_])(sample|trailer|ncop|nced|creditless)([\W_]|$)', caseSensitive: false);
final _specialsDir = RegExp(r'^(specials?|ovas?|oads?|sps?|extras?|season 0+|s0+)$', caseSensitive: false);
final _specialFile = RegExp(r'\b(OVA|OAD)\b|\bSP\s?\d{1,2}\b', caseSensitive: false);

/// The season a file's name or folders state, nearest first; null when they don't.
int? _statedSeason(String path) {
  final file = parseRelease(baseName(path));
  if (file.season != null) return file.season;
  if (_specialFile.hasMatch(baseName(path))) return 0;
  for (var dir = dirName(path); dir.isNotEmpty; dir = dirName(dir)) {
    final name = baseName(dir);
    if (_specialsDir.hasMatch(name.trim())) return 0;
    final d = parseRelease(name);
    if (d.season != null) return d.multiSeason ? null : d.season;
  }
  return null;
}

int _bySeason(int a, int b) => a == b ? 0 : (a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));

int _byEpisode(Episode a, Episode b) {
  final s = _bySeason(a.season, b.season);
  if (s != 0) return s;
  final an = a.number, bn = b.number;
  if (an != null && bn != null && an != bn) return an.compareTo(bn);
  if (an != null && bn == null) return -1;
  if (an == null && bn != null) return 1;
  return 0;
}

/// Video files of a torrent as episodes, in season and episode order, with matched subtitle files.
List<Episode> episodesOf(TorboxTorrent t, {String showKey = ''}) {
  final subs = t.files.where((f) => f.isSubtitle).toList();
  final videos = t.files.where((f) => f.isVideo && !_sample.hasMatch(f.name)).toList();
  // A torrent that is only extras still shows them rather than nothing.
  final list = videos.isNotEmpty ? videos : t.files.where((f) => f.isVideo).toList();
  final byPath = {for (final s in subs) s.path: s};
  final subSeason = {for (final s in subs) s.path: _statedSeason(s.path)};

  final named = parseRelease(t.name);
  final fallback = named.multiSeason ? 1 : named.season ?? 1;
  final stated = {for (final v in list) v: _statedSeason(v.path)};
  final bySeason = <int, List<TorboxFile>>{};
  for (final v in list) {
    bySeason.putIfAbsent(stated[v] ?? fallback, () => []).add(v);
  }
  final eps = <Episode>[];
  bySeason.forEach((season, files) {
    final numbers = packNumbers([for (final v in files) v.name]);
    for (var i = 0; i < files.length; i++) {
      final v = files[i];
      eps.add(Episode(
        t,
        v,
        numbers[i],
        [
          for (final c in matchSubtitles(v.path, subs.map((s) => s.path), guessLanguage))
            // Same episode number, but of another season: not this episode's.
            if (c.score == 100 || subSeason[c.path] == null || subSeason[c.path] == season) (byPath[c.path]!, c),
        ],
        season: season,
        showKey: showKey,
        multiSeason: bySeason.keys.where((s) => s != 0).length > 1,
      ));
    }
  });
  eps.sort((a, b) {
    final c = _byEpisode(a, b);
    return c != 0 ? c : a.file.path.compareTo(b.file.path);
  });
  return eps;
}

String _titleOf(TorboxTorrent t) {
  final first = t.files.where((f) => f.isVideo).firstOrNull ?? t.files.first;
  for (final name in [t.name, first.name, baseName(dirName(first.path))]) {
    final title = showTitle(name);
    if (title.length >= 3 && RegExp(r'\p{L}', unicode: true).hasMatch(title)) return title;
  }
  return guessShowName([t.name, fileStem(first.name), dirName(first.path)]);
}

/// Finished torrents that contain video, one [Show] per title, most recently updated first.
List<Show> buildLibrary(List<TorboxTorrent> torrents) {
  final byTitle = <String, List<TorboxTorrent>>{};
  final aliases = <String, Set<String>>{};
  final titles = <int, String>{};
  for (final t in torrents) {
    if (!t.ready || !t.files.any((f) => f.isVideo)) continue;
    final title = titles[t.id] = _titleOf(t);
    var key = titleKey(title);
    if (key.isEmpty) key = 'torrent ${t.id}';
    byTitle.putIfAbsent(key, () => []).add(t);
    aliases.putIfAbsent(key, () => {}).addAll(titleAliases(t.name));
  }
  final byKey = <String, List<TorboxTorrent>>{};
  mergeTitles(aliases).forEach((key, show) => byKey.putIfAbsent(show, () => []).addAll(byTitle[key]!));
  int newest(DateTime? a, DateTime? b) => (b ?? DateTime(0)).compareTo(a ?? DateTime(0));
  final shows = <(Show, DateTime?)>[];
  byKey.forEach((key, list) {
    list.sort((a, b) => newest(a.updatedAt, b.updatedAt));
    final eps = <Episode>[for (final t in list) ...episodesOf(t, showKey: key)];
    final order = {for (var i = 0; i < eps.length; i++) eps[i]: i}; // Dart's sort isn't stable
    eps.sort((a, b) {
      final c = _byEpisode(a, b);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
    final first = list.reduce((a, b) => a.id < b.id ? a : b);
    shows.add((Show(first, titles[first.id]!, eps), list.first.updatedAt));
  });
  shows.sort((a, b) {
    final c = newest(a.$2, b.$2);
    return c != 0 ? c : a.$1.title.toLowerCase().compareTo(b.$1.title.toLowerCase());
  });
  return [for (final s in shows) s.$1];
}
