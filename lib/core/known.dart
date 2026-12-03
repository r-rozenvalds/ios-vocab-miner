// Known-word status, spelling spread and episode coverage. Port of desktop app/known.py plus the coverage loop
// from desktop MainWindow._update_unknown_counts.
import 'dictionary/dictionary_db.dart';
import 'subtitles/model.dart';
import 'subtitles/tokenizer.dart';

const _order = {'mature': 3, 'learning': 2, 'new': 1};

class KnownWords {
  KnownWords([Map<String, String>? byTerm]) : byTerm = byTerm ?? {};
  final Map<String, String> byTerm; // term as written in Anki -> status
  Map<WordId, String> byId = {}; // dictionary word id -> status
  final Set<String> mined = {}; // mined on the phone since the last snapshot (expressions)

  String? status(String expression, {String text = '', WordId? wordId}) {
    if (mined.contains(expression)) return 'mined';
    var st = byTerm[expression] ?? (text.isNotEmpty ? byTerm[text] : null);
    if (st == null && wordId != null) st = byId[wordId];
    return st;
  }

  String? tokenStatus(Token t) => isVocabulary(t) ? status(t.expression, text: t.text, wordId: t.wordId) : null;

  int get length => byTerm.length;
}

/// Spread each known term's status to every spelling of the same dictionary word.
Map<WordId, String> buildWordIds(DictionaryDB db, Map<String, String> byTerm) {
  final ids = db.wordIds(byTerm.keys.toList());
  final out = <WordId, String>{};
  byTerm.forEach((term, status) {
    for (final wid in ids[term] ?? const <WordId>{}) {
      if ((_order[status] ?? 0) > (_order[out[wid] ?? ''] ?? 0)) out[wid] = status;
    }
  });
  return out;
}

class Coverage {
  int words = 0; // word tokens counted
  int known = 0;
  int unknownUnique = 0;
  int i1Lines = 0;

  double get percent => words > 0 ? 100.0 * known / words : 0.0;

  String summary() => words == 0
      ? ''
      : 'Known ${percent.toStringAsFixed(0)}% of words · $unknownUnique unknown words · $i1Lines i+1 lines';
}

/// Per-line unknown counts (-1 for song lines) and the episode coverage.
(Map<int, int>, Coverage) computeCoverage(
    SubTrack track, Map<int, List<Token>> tokensByLine, KnownWords known, bool Function(SubLine) isSong) {
  final counts = <int, int>{};
  final cov = Coverage();
  final unknownAll = <Object>{};
  tokensByLine.forEach((idx, toks) {
    final unknown = <Object>{};
    final song = isSong(track.lines[idx]);
    for (final t in toks) {
      if (!isVocabulary(t)) continue;
      final st = known.tokenStatus(t);
      if (!song) {
        cov.words++;
        if (st != null) cov.known++;
      }
      if (st == null) unknown.add(t.wordId ?? t.expression);
    }
    counts[idx] = song ? -1 : unknown.length;
    if (!song) {
      unknownAll.addAll(unknown);
      if (unknown.length == 1) cov.i1Lines++;
    }
  });
  cov.unknownUnique = unknownAll.length;
  return (counts, cov);
}
