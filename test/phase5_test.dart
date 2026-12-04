import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/app/analysis.dart';
import 'package:kagayaku_mobile/app/library.dart';
import 'package:kagayaku_mobile/app/settings.dart';
import 'package:kagayaku_mobile/core/subtitles/model.dart';
import 'package:kagayaku_mobile/torbox/client.dart';
import 'package:kagayaku_mobile/ui/home_view.dart';

Show _show(int id, String title) {
  final t = TorboxTorrent(id, title, 0, 'cached', [TorboxFile(id * 10, '$title - 01.mkv', '$title - 01.mkv', 0, 'video/x-matroska')]);
  return Show(t, title, [Episode(t, t.files.first, 1, const [])]);
}

void main() {
  test('lyric runs of at least 45 s become song regions', () {
    final lines = [
      SubLine(0, 1000, 3000, 'こんにちは'),
      // An opening: lyric lines from 30 s to 115 s with small gaps.
      for (var i = 0; i < 10; i++) SubLine(0, 30000 + i * 9000, 36000 + i * 9000, '♪歌詞$i'),
      SubLine(0, 130000, 132000, 'セリフ'),
      // A short insert song (20 s): not skippable.
      SubLine(0, 600000, 610000, '♪短い'),
      SubLine(0, 612000, 620000, '♪短い2'),
    ];
    final runs = songRunsFromLines(SubTrack(lines));
    expect(runs, [(30000, 117000)]);
  });

  test('shows played most recently come first, the rest keep TorBox order', () async {
    final dir = await Directory.systemTemp.createTemp('kgy_set');
    addTearDown(() => dir.delete(recursive: true));
    final settings = await AppSettings.load(dir: dir);
    final a = _show(1, 'A'), b = _show(2, 'B'), c = _show(3, 'C'), d = _show(4, 'D');
    settings.setEpisode(episodeKey(3, 30), {'pos': 1000, 'played': 2000});
    settings.setEpisode(episodeKey(2, 20), {'pos': 1000, 'played': 1000});
    // Downloading or analysing an episode writes state too, but without 'played': not "played".
    settings.setEpisode(episodeKey(4, 40), {'sub': 'jimaku:1:x.srt'});
    expect(sortByLastPlayed([a, b, c, d], settings).map((s) => s.title), ['C', 'B', 'A', 'D']);
  });
}
