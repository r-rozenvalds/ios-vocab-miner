// Episode analysis on a background isolate: every line tokenized with the dictionary, unknown words per line
// (i+1 lines have exactly one) and the episode's coverage. Runs once per opened subtitle track.
import 'dart:isolate';

import '../core/dictionary/deinflect.dart';
import '../core/dictionary/dictionary_db.dart';
import '../core/dictionary/translator.dart';
import '../core/known.dart';
import '../core/subtitles/model.dart';
import '../core/subtitles/tokenizer.dart';

class TrackAnalysis {
  TrackAnalysis(this.tokens, this.unknownByLine, this.coverage);
  final Map<String, List<Token>> tokens; // line text -> tokens (the player's colouring cache)
  final Map<int, int> unknownByLine; // line index -> unknown words (-1 for song lines)
  final Coverage coverage;

  bool isI1(int lineIndex) => unknownByLine[lineIndex] == 1;

  /// Stored per episode, for the episode list.
  Map<String, dynamic> summary() => {
        'pct': coverage.percent.round(),
        'unknown': coverage.unknownUnique,
        'i1': coverage.i1Lines,
        'words': coverage.words,
      };
}

Future<TrackAnalysis> analyzeTrack({
  required String dbPath,
  required String rulesJson,
  required SubTrack track,
  required KnownWords known,
}) =>
    Isolate.run(() {
      final db = DictionaryDB(dbPath);
      try {
        final translator = Translator(db, Deinflector.fromJson(rulesJson));
        final byText = <String, List<Token>>{};
        final byLine = <int, List<Token>>{};
        for (final l in track.lines) {
          byLine[l.index] = byText.putIfAbsent(l.text, () => tokenize(translator, l.text));
        }
        final (counts, cov) = computeCoverage(track, byLine, known, (l) => isSongLine(l.text));
        return TrackAnalysis(byText, counts, cov);
      } finally {
        db.close();
      }
    });

/// Where the opening/ending songs are, from lyric lines (♪) when the file has no OP/ED chapters: a run of song
/// lines (gaps under 15 s) lasting at least 45 s.
List<(int, int)> songRunsFromLines(SubTrack track) {
  final out = <(int, int)>[];
  int? start, end;
  for (final l in track.lines) {
    if (!isSongLine(l.text)) continue;
    final s = track.videoStart(l), e = track.videoEnd(l);
    if (start != null && s - end! < 15000) {
      end = e > end ? e : end;
    } else {
      if (start != null && end! - start >= 45000) out.add((start, end));
      start = s;
      end = e;
    }
  }
  if (start != null && end! - start >= 45000) out.add((start, end));
  return out;
}
