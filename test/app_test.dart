import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/app/dictionary_service.dart';
import 'package:kagayaku_mobile/app/library.dart';
import 'package:kagayaku_mobile/app/settings.dart';
import 'package:kagayaku_mobile/torbox/client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kagayaku_mobile/ui/subtitle_view.dart';

TorboxFile f(int id, String path, [String mime = '']) => TorboxFile(id, path, path.split('/').last, 1, mime);

void main() {
  test('library groups episodes in order, skips extras and unfinished torrents', () {
    final t = TorboxTorrent(1, '[Group] Show Name S01 [1080p]', 0, 'completed', [
      f(10, 'Show Name/[Group] Show Name - 02 [1080p].mkv'),
      f(11, 'Show Name/[Group] Show Name - 01 [1080p].mkv'),
      f(12, 'Show Name/Extras/[Group] Show Name - NCOP [1080p].mkv'),
      f(13, 'Show Name/[Group] Show Name - 01 [1080p].ja.srt'),
      f(14, 'Show Name/[Group] Show Name - 01 [1080p].en.srt'),
    ], updatedAt: DateTime(2026, 1, 2));
    final pending = TorboxTorrent(2, 'Other', 0, 'downloading', []);
    final older = TorboxTorrent(3, 'Older Show', 0, 'completed', [f(20, 'Older Show - 01.mp4')], updatedAt: DateTime(2025));
    final lib = buildLibrary([older, t, pending]);
    expect(lib.map((s) => s.torrent.id), [1, 3]);
    final eps = lib.first.episodes;
    expect(eps.map((e) => e.file.id), [11, 10]);
    expect(eps.first.number, 1);
    expect(eps.first.japaneseCandidates.map((s) => s.id), [13]);
    expect(eps.first.englishCandidates.map((s) => s.id), [14]);
    expect(eps[1].subtitles, isEmpty);
  });

  test('gunzipToFile round-trips data larger than one chunk', () async {
    final dir = await Directory.systemTemp.createTemp('kgy');
    final data = Uint8List.fromList(List.generate(3 << 20, (i) => (i * 31) % 251));
    final path = '${dir.path}/out.bin';
    await gunzipToFile(Uint8List.fromList(gzip.encode(data)), path);
    expect(await File(path).readAsBytes(), data);
    await dir.delete(recursive: true);
  });

  test('settings persist, migrate the spike key and keep episode state', () async {
    final dir = await Directory.systemTemp.createTemp('kgy');
    await File('${dir.path}/spike_settings.json').writeAsString('{"torbox_key":"abc"}');
    final s = await AppSettings.load(dir: dir);
    expect(s.torboxKey, 'abc');
    expect(s.ankiNoteType, 'hiyou');
    s.setEpisode(episodeKey(1, 2), {'pos': 1234});
    s.subtitleSize = 30;
    await s.flush();
    final again = await AppSettings.load(dir: dir);
    expect(again.episode('tb:1:2')['pos'], 1234);
    expect(again.subtitleSize, 30);
    await dir.delete(recursive: true);
  });

  test('charIndexAt maps a tap to the character under it', () {
    const text = '日本語です';
    final p = layoutSubtitle(text, const TextStyle(fontSize: 20), 400);
    final box = p.getBoxesForSelection(const TextSelection(baseOffset: 2, extentOffset: 3)).first.toRect();
    expect(charIndexAt(p, text, box.center), 2);
    expect(charIndexAt(p, text, Offset(box.center.dx, box.bottom + 100)), isNull);
  });
}
