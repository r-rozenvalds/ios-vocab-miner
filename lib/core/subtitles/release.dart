// What a release name says: show title, season, episode (or a range / whole season). Used to group the TorBox library
// and the torrent search by season and episode. Mobile only: the ported episodeNumber (episodes.dart) must stay
// identical to the desktop's, which doesn't know seasons, packs or numbers in titles.
import 'pyre.dart';

class ReleaseInfo {
  const ReleaseInfo({required this.title, this.season, this.lastSeason, this.episode, this.lastEpisode});
  final String title;
  final int? season; // null: not stated
  final int? lastSeason; // "S1-S2": season 1, lastSeason 2
  final int? episode; // null: a whole season, a movie, or unknown
  final int? lastEpisode; // "01-12": episode 1, lastEpisode 12

  bool get multiSeason => lastSeason != null;

  /// One numbered episode, as opposed to a pack (or something without a number).
  bool get isSingle => episode != null && lastEpisode == null;

  /// Whether this can contain the episode: packs without a stated range count, and so do unstated seasons.
  bool covers(int? s, int e) {
    if (s != null && season != null && (s < season! || s > (lastSeason ?? season!))) return false;
    if (episode == null) return true;
    return lastEpisode == null ? episode == e : episode! <= e && e <= lastEpisode!;
  }
}

RegExp _re(String p) => RegExp(p, caseSensitive: false);

final _ext = _re(r'\.(mkv|mp4|m4v|webm|avi|mov|ass|ssa|srt|vtt)$');
final _crcTag = RegExp(r'\[[0-9A-Fa-f]{8}\]');
final _junk = _re(r'\b(?:[hx]\.?\s?26[45]|(?:aac|e?ac-?3|ddp?\+?|flac|opus|dts|truehd)\s?\d\.\d|\d{1,2}[ -]?bits?|'
    r'\d{3,4}[pi]|\d{3,4}x\d{3,4}|\d{2}(?:\.\d+)?\s?fps|[257]\.[01](?:ch)?|(?:19|20)\d{2}[-.]\d{2}(?:[-.]\d{2})?|vol\.?\s?\d+(?:\s?[-~]\s?(?:vol\.?\s?)?\d+)?)\b');

final _seasonRange = [
  _re(r'\bS(\d{1,2})\s?[-~+&>]\s?S(\d{1,2})\b'),
  _re(r'\bSeasons\s*(\d{1,2})\s?[-~+&]\s?(\d{1,2})\b'),
  _re(r'\bSeason\s*(\d{1,2})[-~+&](\d)\b'),
];
final _seasonEpisode = _re(r'\bS(\d{1,2})[ .]?E(\d{1,4})(?:(?:\s?[-~]\s?E|[-~])(\d{1,4})(?![\dp]))?');
final _crossEpisode = _re(r'(?<![\dx])(\d{1,2})x(\d{2,3})(?![\dp])');
final _seasonOnly = [
  _re(r'\bS(\d{1,2})(?:v\d)?\b'),
  _re(r'\bSeason\s*(\d{1,2})(?:v\d)?\b'),
  _re(r'\b(\d{1,2})(?:st|nd|rd|th)\s+Season\b'),
  _re(r'第\s?(\d{1,2})\s?[期季]'),
];
final _roman = RegExp(r'\s(II|III|IV)(?=\s*(?:$|[-\[(:]))');
const _romanValue = {'II': 2, 'III': 3, 'IV': 4};
final _half = _re(r'(?:\s-\s|\bE)\d{1,3}\.5\b');
final _episodeRange = _re(r'\bEp(?:isode)?s?\.?\s?(\d{1,4})\s?[-~&+]\s?(\d{1,4})(?![\dp])');
final _episodePatterns = [
  _re(r'\bEp(?:isode)?s?\.?\s?(\d{1,4})\b'),
  _re(r'\bE\s?(\d{1,4})(?:v\d)?\b'),
  _re(r'第\s?(\d{1,4})\s?[話话回集]'),
  _re(r'\s-\s(\d{1,4})(?:v\d)?\b(?!\.\d)'),
];
// A bare number: "Show 05", "[05]", "05. Title". Not part of a word, size or date, and from 100 on only in brackets:
// otherwise it's rather the title's ("Mob Psycho 100").
final _bareNumber = _re(r'(?<![\da-z.])(\d{2,3})(?:v\d)?(?![\da-z月日年%]|\.\d)');
final _range = _re(r'(?<![\dx.\-])(\d{1,3})(\s?)[-~]\s?(\d{1,3})(?![\dxp.\-])');
final _leadingTag = RegExp(r'^\s*\[(?!\d+\])[^\]]*\]');
final _leadingNumber = RegExp(r'^\s*(\d{1,3})(?:\s?[-._]\s?|\s)(?=\D)');

ReleaseInfo parseRelease(String name) {
  final title = showTitle(name);
  final s = name.replaceFirst(_ext, '').replaceAll(_crcTag, ' ').replaceAll('_', ' ').replaceFirst(_leadingTag, ' ');

  for (final p in _seasonRange) {
    final m = p.firstMatch(s);
    if (m == null) continue;
    final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
    if (a < b) return ReleaseInfo(title: title, season: a, lastSeason: b);
  }
  if (_seasonEpisode.firstMatch(s) case final m?) {
    final e = int.parse(m.group(2)!), last = int.tryParse(m.group(3) ?? '');
    return ReleaseInfo(
        title: title, season: int.parse(m.group(1)!), episode: e, lastEpisode: last != null && last > e ? last : null);
  }
  final t = s.replaceAll(_junk, ' ');
  if (_crossEpisode.firstMatch(t) case final m?) {
    return ReleaseInfo(title: title, season: int.parse(m.group(1)!), episode: int.parse(m.group(2)!));
  }

  int? season;
  var rest = t; // where the episode number is looked for: after the season, when one is stated
  Match? stated; // the first mention: "Season 3 - 12 | S03" is episode 12
  for (final p in _seasonOnly) {
    final m = p.firstMatch(t);
    if (m != null && (stated == null || m.start < stated.start)) stated = m;
  }
  if (stated != null) {
    season = int.parse(stated.group(1)!);
    rest = t.substring(stated.end);
  }
  if (season == null) {
    if (_roman.firstMatch(t) case final m?) {
      season = _romanValue[m.group(1)!];
      rest = t.substring(m.end);
    }
  }
  if (_half.hasMatch(t)) return ReleaseInfo(title: title, season: season); // 12.5: a recap, not episode 12

  if (_episodeRange.firstMatch(rest) case final m?) {
    final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
    if (a < b) return ReleaseInfo(title: title, season: season, episode: a, lastEpisode: b);
  }
  // Overlapping matches: in "100 - 01~12" the range is the second one.
  for (Match? m = _range.firstMatch(rest); m != null; m = _range.allMatches(rest, m.start + m.group(1)!.length).firstOrNull) {
    final a = int.parse(m.group(1)!), b = int.parse(m.group(3)!);
    // "Show 2 - 05" is episode 5 of "Show 2"; "01 - 12" and "1-12" are ranges.
    if (a < b && (m.group(2)!.isEmpty || m.group(1)!.startsWith('0'))) {
      return ReleaseInfo(title: title, season: season, episode: a, lastEpisode: b);
    }
  }
  int? ep;
  for (final p in _episodePatterns) {
    ep ??= int.tryParse(p.firstMatch(rest)?.group(1) ?? '');
  }
  if (ep == null) {
    for (final m in _bareNumber.allMatches(rest)) {
      final n = int.parse(m.group(1)!);
      if (n >= 100 && !(m.start > 0 && rest[m.start - 1] == '[')) continue;
      ep = n;
      break;
    }
  }
  ep ??= int.tryParse(_leadingNumber.firstMatch(t)?.group(1) ?? '');
  return ReleaseInfo(title: title, season: season, episode: ep);
}

final _brackets = RegExp(r'\[[^\]]*\]|\([^)]*\)');
final _cut = _re(r'[{★]|\bVol\s?\d|\bS\d{1,2}(?:[ .]?E\d+|(?:v\d)?\b)|\bSeasons?\s*\d|\b\d{1,2}(?:st|nd|rd|th)\s+Season\b|第\s?\d+\s?[期季話回]|'
    r'\bE(?:ps?)?\s*\d+\b|\bEpisode\s?\d+|\s-\s\d{1,4}(?:v\d)?\b|\b\d{1,2}x\d{2,3}\b|\b\d{3,4}[pi]\b|'
    r'\b(?:BD|BDRip|BDRemux|Blu-?ray|WEB|WEB-?DL|WEB-?Rip|HDTV|DVD|DVDRip|HEVC|x26[45]|Batch|Complete)\b|'
    r'\s0\d{1,2}(?:v\d)?(?:\s|$)|\s\d{1,3}[-~]\d{1,3}\b');
final _cjk = RegExp(r'[\u3000-\u30ff\u3400-\u9fff\uff00-\uffef]+');
final _latin = RegExp('[A-Za-z]');

/// The show's name without group tags, season, episode and quality. Of a bilingual name
/// ("学生会也有洞！ Seitokai ni mo Ana wa Aru!") the Latin part, so different groups' releases get the same title.
String showTitle(String name) {
  // "【Group】★10月新番★[Title][11]": the first bracket after the group that reads like a title.
  final n = name.replaceFirst(RegExp(r'^\s*【[^】]*】\s*(?=[\[★])'), '').replaceFirst(RegExp(r'^★[^★]*★'), '');
  final title = _title(n);
  if (title.isNotEmpty) return title;
  final inside = [for (final m in RegExp(r'\[([^\]]*)\]').allMatches(n)) m.group(1)!];
  for (final s in name.startsWith('【') ? inside : inside.skip(1)) {
    final t = _title(s);
    if (RegExp(r'\p{L}', unicode: true).allMatches(t).length >= 3 && !_cut.hasMatch(s.trimLeft().split(' ').first)) return t;
  }
  return '';
}

String _title(String name) {
  var t = name.replaceFirst(_ext, '').replaceAll(_brackets, ' ').replaceAll(RegExp(r'[._]+'), ' ');
  final parts = t.split(RegExp(r'\s*[|/]\s*')).where((p) => p.trim().isNotEmpty).toList();
  if (parts.length > 1) {
    t = parts.firstWhere((p) => _latin.allMatches(p.replaceFirst(_cut, '')).length >= 4, orElse: () => parts.first);
  }
  t = t.trim().replaceFirst(RegExp(r'^\d{1,3}\s?-\s'), ''); // "01 - Title"
  for (final m in _cut.allMatches(t)) {
    if (t.substring(0, m.start).trim().isEmpty) continue;
    t = t.substring(0, m.start);
    break;
  }
  t = t.replaceFirst(RegExp(r'\s(?:II|III|IV)\s*$'), '');
  final latin = t.replaceAll(RegExp('(?:${_cjk.pattern})\\d*'), ' ');
  if (_latin.allMatches(latin).length >= 4) t = latin;
  return pyStrip(t.replaceAll(RegExp(r'\s+'), ' '), ' -+:,~');
}

/// Titles that differ only in case, spaces and punctuation are the same show.
String titleKey(String title) => title.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// Other names of the show in a release name, as [titleKey]s: "Title | Other title", "Title S01E01 (Other title, …)".
Set<String> titleAliases(String name) {
  final s = name.replaceFirst(_ext, '');
  final out = <String>{};
  for (final part in [
    for (final m in RegExp(r'[\[({]([^\])}]*)[\])}]').allMatches(s)) ...m.group(1)!.split(RegExp(r',|\s?[|/]\s?')),
    ...s.replaceAll(_brackets, ' ').split(RegExp(r'\s[|/]\s')),
  ]) {
    final key = titleKey(_title(part));
    if (key.length >= 6) out.add(key);
  }
  return out;
}

/// Which titles are the same show: a title that another release names as its alternative title is merged with it.
/// [aliases]: every title key with its releases' [titleAliases]. Returns title key → the first one of its show.
Map<String, String> mergeTitles(Map<String, Set<String>> aliases) {
  final parent = {for (final k in aliases.keys) k: k};
  final order = {for (final (i, k) in aliases.keys.indexed) k: i};
  String root(String k) => parent[k] == k ? k : root(parent[k]!);
  aliases.forEach((key, others) {
    for (final o in others) {
      if (!parent.containsKey(o)) continue;
      final a = root(key), b = root(o);
      if (a == b) continue;
      if (order[a]! < order[b]!) {
        parent[b] = a;
      } else {
        parent[a] = b;
      }
    }
  });
  return {for (final k in aliases.keys) k: root(k)};
}

/// The [Group] tag, lower-case, or ''.
String releaseGroup(String name) => RegExp(r'^\s*\[([^\]]+)\]').firstMatch(name)?.group(1)!.toLowerCase() ?? '';

/// "1080p" etc., or ''.
String resolution(String name) => _re(r'\b(2160|1080|720|480)[pi]\b').firstMatch(name)?.group(0)!.toLowerCase() ?? '';

/// Episode numbers for the files of one season in a pack. When the parsed numbers mostly repeat, they come from the
/// title ("Mob Psycho 100 01"): use the number in which the names differ instead.
List<int?> packNumbers(List<String> names) {
  final parsed = [for (final n in names) parseRelease(n).episode];
  if (names.length < 3 || parsed.toSet().length > names.length / 2) return parsed;
  final nums = [
    for (final n in names)
      [
        for (final m in RegExp(r'\d{1,4}').allMatches(n.replaceFirst(_ext, '').replaceAll(_crcTag, ' ').replaceAll(_junk, ' ')))
          int.parse(m.group(0)!),
      ],
  ];
  final count = nums.map((l) => l.length).reduce((a, b) => a < b ? a : b);
  for (var i = 0; i < count; i++) {
    final col = [for (final l in nums) l[i]];
    if (col.toSet().length == names.length) return col;
  }
  return parsed;
}

/// A typed search such as "frieren s2e5 1080p" → the words to search for, and the wanted season and episode.
({String text, int? season, int? episode}) parseSearchQuery(String q) {
  int? season, episode;
  var t = q;
  String take(RegExp p, void Function(Match) f) {
    final m = p.firstMatch(t);
    if (m == null) return t;
    f(m);
    return t.replaceRange(m.start, m.end, ' ');
  }

  t = take(_re(r'\bS(\d{1,2})\s?E(\d{1,4})\b'), (m) {
    season = int.parse(m.group(1)!);
    episode = int.parse(m.group(2)!);
  });
  if (episode == null) t = take(_re(r'\b(?:E|EP|Episode)\.?\s?(\d{1,4})\b'), (m) => episode = int.parse(m.group(1)!));
  if (season == null) t = take(_re(r'\b(?:S|Season\s?)(\d{1,2})\b'), (m) => season = int.parse(m.group(1)!));
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return (text: q.trim(), season: null, episode: null);
  return (text: t, season: season, episode: episode);
}
