// Turns the TorBox torrent list into shows and episodes, with each episode's subtitle files.
import '../core/subtitles/episodes.dart';
import '../core/subtitles/parser.dart';
import '../torbox/client.dart';

class Episode {
  Episode(this.torrent, this.file, this.number, this.subtitles);
  final TorboxTorrent torrent;
  final TorboxFile file;
  final int? number;
  final List<(TorboxFile, SubtitleCandidate)> subtitles; // best match first

  String get title => number != null ? 'Episode $number' : fileStem(file.name);

  /// Subtitle files likely to be Japanese first, then unknown-language ones (checked after download).
  List<TorboxFile> get japaneseCandidates => [
        for (final s in subtitles) if (s.$2.language == 'ja') s.$1,
        for (final s in subtitles) if (s.$2.language == '') s.$1,
      ];

  List<TorboxFile> get englishCandidates => [for (final s in subtitles) if (s.$2.language == 'en') s.$1];
}

class Show {
  Show(this.torrent, this.title, this.episodes);
  final TorboxTorrent torrent;
  final String title;
  final List<Episode> episodes;
}

final _sample = RegExp(r'(^|[\W_])(sample|trailer|ncop|nced|creditless)([\W_]|$)', caseSensitive: false);

/// Video files of a torrent as episodes, in episode order, with matched subtitle files.
List<Episode> episodesOf(TorboxTorrent t) {
  final subs = t.files.where((f) => f.isSubtitle).toList();
  final videos = t.files.where((f) => f.isVideo && !_sample.hasMatch(f.name)).toList();
  // A torrent that is only extras still shows them rather than nothing.
  final list = videos.isNotEmpty ? videos : t.files.where((f) => f.isVideo).toList();
  final byPath = {for (final s in subs) s.path: s};
  final eps = [
    for (final v in list)
      Episode(t, v, episodeNumber(v.name), [
        for (final c in matchSubtitles(v.path, subs.map((s) => s.path), guessLanguage)) (byPath[c.path]!, c),
      ]),
  ];
  eps.sort((a, b) {
    final an = a.number, bn = b.number;
    if (an != null && bn != null && an != bn) return an.compareTo(bn);
    if (an != null && bn == null) return -1;
    if (an == null && bn != null) return 1;
    return a.file.path.compareTo(b.file.path);
  });
  return eps;
}

/// Finished torrents that contain video, most recently updated first.
List<Show> buildLibrary(List<TorboxTorrent> torrents) {
  final shows = <Show>[];
  for (final t in torrents) {
    if (!t.ready) continue;
    final eps = episodesOf(t);
    if (eps.isEmpty) continue;
    final first = eps.first.file;
    shows.add(Show(t, guessShowName([t.name, fileStem(first.name), dirName(first.path)]), eps));
  }
  shows.sort((a, b) {
    final ua = a.torrent.updatedAt, ub = b.torrent.updatedAt;
    if (ua != null && ub != null && ua != ub) return ub.compareTo(ua);
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  });
  return shows;
}
