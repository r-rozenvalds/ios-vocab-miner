// The background episode analysis (isolate: own db connection + translator) against a real dictionary.
// Runs with the fixture mini dictionary, or the full one via KAGAYAKU_DICT_DB.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/app/analysis.dart';
import 'package:kagayaku_mobile/core/known.dart';
import 'package:kagayaku_mobile/core/subtitles/model.dart';

void main() {
  final dbPath = Platform.environment['KAGAYAKU_DICT_DB'] ?? 'test/fixtures/mini.db';
  final rules = File('assets/dictionary/ja_transforms.json').readAsStringSync();

  test('analysis tokenizes every line and counts unknown words per line', () async {
    final track = SubTrack([
      SubLine(0, 1000, 2000, '猫を見た'),
      SubLine(0, 3000, 4000, '猫を見た'), // same text: tokenized once
      SubLine(0, 5000, 6000, '♪らららー'),
    ]);
    final a = await analyzeTrack(dbPath: dbPath, rulesJson: rules, track: track, known: KnownWords({'見る': 'mature'}));
    expect(a.tokens.keys, unorderedEquals(['猫を見た', '♪らららー']));
    expect(a.unknownByLine[2], -1); // song line
    expect(a.unknownByLine[0], a.unknownByLine[1]);
    // The fixture mini dictionary doesn't have these words; the full one (CI) does.
    if (Platform.environment['KAGAYAKU_DICT_DB'] != null) expect(a.coverage.words, greaterThan(0));
    final s = a.summary();
    expect(s.keys, containsAll(['pct', 'unknown', 'i1', 'words']));
  });
}
