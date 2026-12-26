import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/app/library.dart';
import 'package:kagayaku_mobile/core/subtitles/release.dart';
import 'package:kagayaku_mobile/subs/jimaku.dart';
import 'package:kagayaku_mobile/torbox/client.dart';
import 'package:kagayaku_mobile/torbox/search.dart';

TorboxFile f(int id, String path) => TorboxFile(id, path, path.split('/').last, 1, '');
TorboxTorrent t(int id, String name, List<String> paths) =>
    TorboxTorrent(id, name, 0, 'cached', [for (var i = 0; i < paths.length; i++) f(i, paths[i])], updatedAt: DateTime(2026, 1, id));

NyaaResult r(String title) => NyaaResult(
    title: title, hash: title, size: 1, seeders: 1, leechers: 0, downloads: 0, category: '', trusted: false, remake: false);

void main() {
  test('release names', () {
    // name → title, season, last season, episode, last episode
    const cases = <String, (String, int?, int?, int?, int?)>{
      '[Prejudice-Studio] 学生会也有洞！ Seitokai ni mo Ana wa Aru! - 04 [B-Intl WEB-DL 1080P AVC 8Bit AAC MKV][简繁内封].mkv':
          ('Seitokai ni mo Ana wa Aru!', null, null, 4, null),
      '[Sosuke] Seitokai ni mo Ana wa Aru! - 05 [WEB 1080p].mkv': ('Seitokai ni mo Ana wa Aru!', null, null, 5, null),
      '[Judas] Frieren - S02E06v2.mkv': ('Frieren', 2, null, 6, null),
      '[Judas] Sousou no Frieren (Season 2) [1080p][HEVC x265 10bit]': ('Sousou no Frieren', 2, null, null, null),
      '[SubsPlease] Sousou no Frieren S2 - 05 (1080p) [ABCDEF12].mkv': ('Sousou no Frieren', 2, null, 5, null),
      '[AI-Raws] 葬送のフリーレン / Frieren: Beyond Journey`s End S1-S2 BDRip 1080p MKV':
          ('Frieren: Beyond Journey`s End', 1, 2, null, null),
      '[SubsPlease] Bocchi the Rock! (01-12) (1080p) [Batch]': ('Bocchi the Rock!', null, null, 1, 12),
      'Smoking.Behind.the.Supermarket.With.You.S01E12.1080p.NF.WEB-DL.DUAL.AAC2.0.H.264.mkv':
          ('Smoking Behind the Supermarket With You', 1, null, 12, null),
      'Show.Name.S01.1080p.WEB-DL.AAC2.0.H.264-GRP': ('Show Name', 1, null, null, null),
      'Show Name 2nd Season - 03 [720p].mkv': ('Show Name', 2, null, 3, null),
      'Mob Psycho 100 S2 [1080p]': ('Mob Psycho 100', 2, null, null, null),
      'Mob Psycho 100 II - 05.mkv': ('Mob Psycho 100', 2, null, 5, null),
      '[Group] Show - 07v2 [1080p x265 10bit].mkv': ('Show', null, null, 7, null),
      '[Group] Show S01E01-E12 [1080p]': ('Show', 1, null, 1, 12),
      '[VCB-Studio] BOCCHI THE ROCK! [01][Ma10p_1080p][x265_flac].mkv': ('BOCCHI THE ROCK!', null, null, 1, null),
      'Show - 12.5 [1080p].mkv': ('Show', null, null, null, null),
      'Movie (2019) [1080p].mkv': ('Movie', null, null, null, null),
      'Show 1x05.mkv': ('Show', 1, null, 5, null),
      // Real Nyaa titles that were misread at first.
      '[Ñ] Mob Psycho 100 [BD 1080p]': ('Mob Psycho 100', null, null, null, null),
      '[Kashikoi]_Mob_Psycho_100_-_01~12_[BDRip_1920x1080_FLAC][Sub_Esp][MKV]': ('Mob Psycho 100', null, null, 1, 12),
      '[Xspitfire911] Mob Psycho 100 S01 > S03 BDRIP 1080p X265 10bit VOSTFR': ('Mob Psycho 100', 1, 3, null, null),
      'One-Punch Man Season 3 - 12 | S03 [English Dub][1080p]': ('One-Punch Man', 3, null, 12, null),
      '[Anime Time] One Punch Man - Season 3 (Episodes 1-12) [1080p][HEVC 10bit x265][AAC][Batch]': ('One Punch Man', 3, null, 1, 12),
      '[AUTISM] Sousou no Frieren - S01v2 (BD Remux 1080p AVC FLAC/TrueHD/AAC 2.0/5.1)': ('Sousou no Frieren', 1, null, null, null),
      'BOCCHI THE ROCK! - S01 v2 - (BD Remux 1080p H.264 FLAC)-realpinkgirl321': ('BOCCHI THE ROCK!', 1, null, null, null),
      '[Sosuke] Seitokai ni mo Ana wa Aru! [WEB 1080p][Esp LA] Eps. 9 & 10': ('Seitokai ni mo Ana wa Aru!', null, null, 9, 10),
      '【喵萌奶茶屋】★10月新番★[学生会也有洞 / Seitokai ni mo Ana wa Aru!][11][1080p][简日双语]':
          ('Seitokai ni mo Ana wa Aru!', null, null, 11, null),
      '[ReinForce] Seitokai ni mo Ana wa Aru! Vol 1 (BDRip 1920x1080 x264 FLAC)': ('Seitokai ni mo Ana wa Aru!', null, null, null, null),
    };
    cases.forEach((name, want) {
      final i = parseRelease(name);
      expect((i.title, i.season, i.lastSeason, i.episode, i.lastEpisode), want, reason: name);
    });
  });

  test('releases of one show are merged, by season and episode', () {
    final lib = buildLibrary([
      t(1, '[Judas] Frieren (Season 1) [1080p]', ['F/[Judas] Frieren - S01E01.mkv', 'F/[Judas] Frieren - S01E02.mkv']),
      t(2, '[SubsPlease] Frieren S2 - 01 (1080p).mkv', ['[SubsPlease] Frieren S2 - 01 (1080p).mkv']),
      t(3, '[Judas] Frieren - S02E01.mkv', ['[Judas] Frieren - S02E01.mkv']),
      t(4, '[Judas] Frieren - S02E02.mkv', ['[Judas] Frieren - S02E02.mkv']),
      t(5, 'Other - 01.mkv', ['Other - 01.mkv']),
    ]);
    expect(lib.map((s) => s.title), ['Other', 'Frieren']);
    final s = lib[1];
    expect(s.torrent.id, 1);
    expect(s.seasons, [1, 2]);
    expect(s.groups.map((g) => (g.season, g.number, g.releases.length)), [(1, 1, 1), (1, 2, 1), (2, 1, 2), (2, 2, 1)]);
    // Next/previous: one release per episode, the same group's when there is one.
    final judas = s.find(4, 0)!;
    expect(s.playlist(judas).map((e) => e.torrent.id), [1, 1, 3, 4]);
    // Continuing uses the release that was played.
    expect(s.groups[2].best(played: (e) => e.torrent.id == 2 ? 9 : 0).torrent.id, 2);
  });

  test('a multi-season pack keeps its seasons and their subtitles apart', () {
    final eps = episodesOf(t(1, '[G] Show S1-S2 [BD 1080p]', [
      'Show S1-S2/Season 2/Show - 01.mkv',
      'Show S1-S2/Season 1/Show - 02.mkv',
      'Show S1-S2/Season 1/Show - 01.mkv',
      'Show S1-S2/Specials/Show - 01.mkv',
      'Show S1-S2/Season 1/Subs/Show 01 ja.srt',
      'Show S1-S2/Season 2/Subs/Show 01 ja.srt',
    ]));
    expect(eps.map((e) => (e.season, e.number)), [(1, 1), (1, 2), (2, 1), (0, 1)]);
    expect(eps.map((e) => e.title), ['Episode 1', 'Episode 2', 'S2 · Episode 1', 'Special 1']);
    expect(eps[0].japaneseCandidates.map((s) => s.id), [4]);
    expect(eps[2].japaneseCandidates.map((s) => s.id), [5]);
    expect(eps[0].multiSeason, isTrue);
  });

  test('a season pack whose files don\'t say the season, and a number in the title', () {
    final eps = episodesOf(t(1, 'Mob Psycho 100 S2 [1080p]', ['x/Mob Psycho 100 03.mkv', 'x/Mob Psycho 100 01.mkv', 'x/Mob Psycho 100 02.mkv']));
    expect(eps.map((e) => (e.season, e.number)), [(2, 1), (2, 2), (2, 3)]);
  });

  test('search queries', () {
    expect(parseSearchQuery('seitokai ni mo e05'), (text: 'seitokai ni mo', season: null, episode: 5));
    expect(parseSearchQuery('frieren s2e5 1080p'), (text: 'frieren 1080p', season: 2, episode: 5));
    expect(parseSearchQuery('frieren season 2'), (text: 'frieren', season: 2, episode: null));
    expect(parseSearchQuery('frieren 1080p'), (text: 'frieren 1080p', season: null, episode: null));
    expect(searchTerms('seitokai ni mo e05'), ['seitokai ni mo', 'seitokai ni mo 05', 'seitokai ni mo S01E05']);
    expect(searchTerms('frieren'), ['frieren']);
  });

  test('search results by season and episode; packs that hold the wanted episode stay', () {
    final all = [
      r('[A] Show - 05 [1080p]'), r('[B] Show S01E05 1080p'), r('[A] Show - 04 [1080p]'), r('[C] Show S01 [BD 1080p]'),
      r('[C] Show S2 [1080p]'), r('[D] Show (01-04) [Batch]'), r('[E] Show S1-S2 [BD]'),
    ];
    final g = groupResults(all);
    expect(g.map((x) => (x.title, x.season)), [('Show', 1), ('Show', 2), ('Show', null)]);
    expect(g.first.episodes.map((e) => (e.$1, e.$2.length)), [(null, 2), (5, 2), (4, 1)]);
    final five = groupResults(all, season: 1, episode: 5);
    expect(five.first.episodes.map((e) => (e.$1, e.$2.length)), [(null, 1), (5, 2)]);
    expect(five.map((x) => x.season), [1, null]);
  });

  test('alternative titles in brackets join the English and romaji names', () {
    final g = groupResults([
      r('[ToonsHub] Even the Student Council Has Its Holes S01E11 1080p WEB-DL AAC2.0 H.264 (Seitokai ni mo Ana wa Aru!, Multi-Subs)'),
      r('[shincaps] Seitokai ni mo Ana wa Aru! - 11 (AT-X 1440x1080 MPEG2 AAC).ts'),
      r('[X] Another Show - 11 (Multi-Subs)'),
    ]);
    expect(g.map((x) => x.episodes.single.$2.length), [2, 1]);
  });

  test('cache names fit the 255-byte limit and stay the same for short URLs', () {
    expect(cacheName('https://jimaku.cc/entry/1/download/a%20b.srt'), 'jimaku.cc_entry_1_download_a_20b.srt');
    final long = 'https://jimaku.cc/entry/1/download/${Uri.encodeComponent('葬送のフリーレン' * 6)}';
    final a = cacheName('$long.01.srt'), b = cacheName('$long.02.srt');
    expect(a.length, lessThan(200));
    expect(a, endsWith('.srt'));
    expect(a, isNot(b));
    expect(cacheName('$long.01.srt'), a);
  });
}
