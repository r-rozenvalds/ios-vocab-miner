// Finding torrents to add to TorBox: Nyaa's RSS search (public, no key) and magnet-link helpers.
// TorBox's own search service isn't documented for the Essential plan, so the app searches Nyaa and adds the pick
// with createtorrent; checkcached marks the results TorBox already has (those are ready at once).
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/subtitles/release.dart';

class NyaaCategory {
  const NyaaCategory(this.id, this.label);
  final String id;
  final String label;
}

const nyaaCategories = [
  NyaaCategory('1_0', 'All anime'),
  NyaaCategory('1_2', 'English-translated'),
  NyaaCategory('1_4', 'Raw'),
];

class NyaaResult {
  NyaaResult({
    required this.title,
    required this.hash,
    required this.size,
    required this.seeders,
    required this.leechers,
    required this.downloads,
    required this.category,
    required this.trusted,
    required this.remake,
    this.published,
    this.viewUrl = '',
  });
  final String title;
  final String hash; // lower-case hex info hash
  final int size;
  final int seeders;
  final int leechers;
  final int downloads;
  final String category;
  final bool trusted;
  final bool remake;
  final DateTime? published;
  final String viewUrl;

  String get magnet => magnetFor(hash, title);
}

/// Public trackers, so TorBox can find peers for a torrent it doesn't have cached yet.
const _trackers = [
  'http://nyaa.tracker.wf:7777/announce',
  'udp://open.stealth.si:80/announce',
  'udp://tracker.opentrackr.org:1337/announce',
  'udp://exodus.desync.com:6969/announce',
];

String magnetFor(String hash, String name) =>
    'magnet:?xt=urn:btih:$hash'
    '&dn=${Uri.encodeQueryComponent(name)}'
    '${_trackers.map((t) => '&tr=${Uri.encodeQueryComponent(t)}').join()}';

/// A magnet link's info hash (lower-case hex) and display name, or null if [text] holds no magnet link. Accepts a
/// link inside other text (e.g. a copied paragraph), and a bare 40-character hex hash.
({String hash, String name, String magnet})? parseMagnet(String text) {
  final t = text.trim();
  final bare = RegExp(r'^[0-9a-fA-F]{40}$').firstMatch(t);
  if (bare != null) {
    final h = t.toLowerCase();
    return (hash: h, name: '', magnet: magnetFor(h, ''));
  }
  final m = RegExp(r'magnet:\?[^\s"<>]+', caseSensitive: false).firstMatch(t);
  if (m == null) return null;
  final link = m.group(0)!;
  final xt = RegExp(r'xt=urn:btih:([0-9a-zA-Z]+)', caseSensitive: false).firstMatch(link);
  if (xt == null) return null;
  var hash = xt.group(1)!;
  if (hash.length == 32) hash = _base32ToHex(hash);
  if (hash.length != 40) return null;
  final dn = RegExp(r'[?&]dn=([^&]*)').firstMatch(link);
  var name = '';
  if (dn != null) {
    try {
      name = Uri.decodeQueryComponent(dn.group(1)!);
    } catch (_) {
      name = dn.group(1)!;
    }
  }
  return (hash: hash.toLowerCase(), name: name, magnet: link);
}

String _base32ToHex(String s) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  var bits = 0, value = 0;
  final out = StringBuffer();
  for (final c in s.toUpperCase().split('')) {
    final v = alphabet.indexOf(c);
    if (v < 0) return '';
    value = (value << 5) | v;
    bits += 5;
    while (bits >= 4) {
      bits -= 4;
      out.write(((value >> bits) & 0xf).toRadixString(16));
    }
  }
  return out.toString();
}

/// "1.2 GiB" → bytes.
int parseNyaaSize(String s) {
  final m = RegExp(r'([\d.]+)\s*([KMGT]i?B|Bytes|B)', caseSensitive: false).firstMatch(s);
  if (m == null) return 0;
  final n = double.tryParse(m.group(1)!) ?? 0;
  final unit = m.group(2)!.toUpperCase();
  final p = switch (unit[0]) {
    'K' => 1,
    'M' => 2,
    'G' => 3,
    'T' => 4,
    _ => 0,
  };
  return (n * (1 << (10 * p))).round();
}

String _unescape(String s) => s
    .replaceAllMapped(RegExp(r'&#(\d+);'), (m) => String.fromCharCode(int.parse(m.group(1)!)))
    .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

String _tag(String item, String name) {
  final m = RegExp('<$name(?:\\s[^>]*)?>(.*?)</$name>', dotAll: true).firstMatch(item);
  if (m == null) return '';
  var v = m.group(1)!.trim();
  if (v.startsWith('<![CDATA[') && v.endsWith(']]>')) return v.substring(9, v.length - 3);
  return _unescape(v);
}

DateTime? _rfc822(String s) {
  // "Tue, 01 Dec 2026 03:54:45 -0000"
  final m = RegExp(r'(\d{1,2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2})').firstMatch(s);
  if (m == null) return null;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final mon = months.indexOf(m.group(2)!) + 1;
  if (mon == 0) return null;
  int g(int i) => int.parse(m.group(i)!);
  return DateTime.utc(g(3), mon, g(1), g(4), g(5), g(6));
}

List<NyaaResult> parseNyaaRss(String xml) => [
  for (final m in RegExp(r'<item>(.*?)</item>', dotAll: true).allMatches(xml))
    if (_tag(m.group(1)!, 'nyaa:infoHash') case final hash when hash.length == 40)
      NyaaResult(
        title: _tag(m.group(1)!, 'title'),
        hash: hash.toLowerCase(),
        size: parseNyaaSize(_tag(m.group(1)!, 'nyaa:size')),
        seeders: int.tryParse(_tag(m.group(1)!, 'nyaa:seeders')) ?? 0,
        leechers: int.tryParse(_tag(m.group(1)!, 'nyaa:leechers')) ?? 0,
        downloads: int.tryParse(_tag(m.group(1)!, 'nyaa:downloads')) ?? 0,
        category: _tag(m.group(1)!, 'nyaa:category'),
        trusted: _tag(m.group(1)!, 'nyaa:trusted') == 'Yes',
        remake: _tag(m.group(1)!, 'nyaa:remake') == 'Yes',
        published: _rfc822(_tag(m.group(1)!, 'pubDate')),
        viewUrl: _tag(m.group(1)!, 'guid'),
      ),
];

class NyaaClient {
  NyaaClient({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  /// [search], understanding "show e05", "show s2e5" and "show season 2": Nyaa only matches whole words, so it's asked
  /// for the different ways releases write that. Fails only when every request does.
  Future<List<NyaaResult>> searchEpisodes(String query, {String category = '1_0', bool trustedOnly = false}) async {
    Object? error;
    final lists = await Future.wait([
      for (final q in searchTerms(query))
        search(q, category: category, trustedOnly: trustedOnly).then<List<NyaaResult>?>((r) => r, onError: (Object e) {
          error = e;
          return null;
        }),
    ]);
    if (lists.every((l) => l == null)) throw error!;
    return {for (final l in lists) for (final r in l ?? const <NyaaResult>[]) r.hash: r}.values.toList();
  }

  /// Up to 75 results (Nyaa's RSS page size), newest first.
  Future<List<NyaaResult>> search(String query, {String category = '1_0', bool trustedOnly = false}) async {
    final uri = Uri.https('nyaa.si', '/', {'page': 'rss', 'q': query, 'c': category, 'f': trustedOnly ? '2' : '0'});
    final r = await _http.get(uri).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('Nyaa HTTP ${r.statusCode}');
    return parseNyaaRss(utf8.decode(r.bodyBytes, allowMalformed: true));
  }
}

/// The Nyaa searches for a typed query (see [NyaaClient.searchEpisodes]).
List<String> searchTerms(String query) {
  final q = parseSearchQuery(query);
  String two(int n) => '$n'.padLeft(2, '0');
  final s = q.season, e = q.episode;
  if (e != null) {
    return [
      s == null || s == 1 ? q.text : '${q.text} S${two(s)}',
      s == null || s == 1 ? '${q.text} ${two(e)}' : '${q.text} S$s ${two(e)}',
      '${q.text} S${two(s ?? 1)}E${two(e)}',
    ];
  }
  if (s != null) return ['${q.text} S${two(s)}', '${q.text} S$s', '${q.text} Season $s'];
  return [query.trim()];
}

/// Search results of one season of a show.
class SearchGroup {
  SearchGroup(this.title, this.season);
  final String title;
  final int? season; // null: packs of several seasons

  /// Episode number → its releases, newest episode first. Number null comes first: whole seasons, batches, movies.
  final List<(int?, List<NyaaResult>)> episodes = [];
}

/// Groups results by show, season and episode, keeping their order within an episode. With [episode] (and [season]),
/// only what can contain it. Shows with the most results come first.
List<SearchGroup> groupResults(List<NyaaResult> results, {int? season, int? episode}) {
  final shows = <String, Map<int?, Map<int?, List<NyaaResult>>>>{};
  final titles = <String, String>{};
  final counts = <String, int>{};
  final info = {for (final r in results) r: parseRelease(r.title)};
  final aliases = <String, Set<String>>{};
  info.forEach((r, i) => aliases
      .putIfAbsent(titleKey(i.title.isEmpty ? r.title : i.title), () => {})
      .addAll(titleAliases(r.title)));
  final merged = mergeTitles(aliases);
  for (final r in results) {
    final i = info[r]!;
    if (episode != null && !i.covers(season, episode)) continue;
    if (episode == null && season != null && i.season != null && !(i.season! <= season && season <= (i.lastSeason ?? i.season!))) {
      continue;
    }
    final title = i.title.isEmpty ? r.title : i.title;
    final key = merged[titleKey(title)]!;
    titles.putIfAbsent(key, () => title);
    counts[key] = (counts[key] ?? 0) + 1;
    shows
        .putIfAbsent(key, () => {})
        .putIfAbsent(i.multiSeason ? null : i.season ?? 1, () => {})
        .putIfAbsent(i.isSingle ? i.episode : null, () => [])
        .add(r);
  }
  final order = shows.keys.toList();
  final first = {for (var i = 0; i < order.length; i++) order[i]: i};
  order.sort((a, b) => counts[a] != counts[b] ? counts[b]!.compareTo(counts[a]!) : first[a]!.compareTo(first[b]!));
  final out = <SearchGroup>[];
  for (final key in order) {
    final seasons = shows[key]!;
    for (final s in seasons.keys.toList()..sort((a, b) => (a ?? 1000).compareTo(b ?? 1000))) {
      final eps = seasons[s]!;
      final g = SearchGroup(titles[key]!, s);
      for (final e in eps.keys.toList()..sort((a, b) => (b ?? 100000).compareTo(a ?? 100000))) {
        g.episodes.add((e, eps[e]!));
      }
      out.add(g);
    }
  }
  return out;
}
