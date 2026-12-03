// Split subtitle lines into words with the same scanner the lookup uses.
// Port of desktop app/subtitles/tokenizer.py.
import '../dictionary/dictionary_db.dart';
import '../dictionary/kana.dart';
import '../dictionary/translator.dart';

class Token {
  const Token(this.start, this.end, this.text,
      {this.expression = '', this.reading = '', this.wordId, this.pos = const {}, this.rank});
  final int start; // offset in the line text (UTF-16)
  final int end;
  final String text;
  final String expression; // dictionary form, '' if not a dictionary word
  final String reading;
  final WordId? wordId; // shared by every spelling
  final Set<String> pos; // part-of-speech tags of all senses (n, v5, int, prt…)
  final int? rank; // frequency rank, if a frequency dictionary knows the word
}

/// Very common grammatical words that would otherwise light up every line.
const skipWords = {
  'の', 'は', 'が', 'を', 'に', 'で', 'と', 'も', 'へ', 'や', 'か', 'よ', 'ね', 'な', 'わ', 'ぞ', 'ぜ', 'さ', //
  'て', 'た', 'だ', 'です', 'ます', 'する', 'いる', 'ある', 'なる', 'これ', 'それ', 'あれ', 'この', 'その', //
  'あの', 'から', 'まで', 'より', 'けど', 'でも', 'って', 'という', 'こと', 'もの', 'ない',
};

List<Token> tokenize(Translator translator, String text) {
  final tokens = <Token>[];
  var i = 0;
  while (i < text.length) {
    if (!isJapaneseCode(text.codeUnitAt(i))) {
      var j = i + 1;
      while (j < text.length && !isJapaneseCode(text.codeUnitAt(j))) {
        j++;
      }
      tokens.add(Token(i, j, text.substring(i, j)));
      i = j;
      continue;
    }
    final res = _pick(translator.findTerms(text.substring(i)), text, i);
    if (res == null) {
      // Unknown katakana runs (names like ギルベルト) become one token instead of single characters.
      final j = _isKatakana(text.codeUnitAt(i)) ? _katakanaRunEnd(text, i) : i + 1;
      tokens.add(Token(i, j, text.substring(i, j)));
      i = j;
      continue;
    }
    final e = res.entry;
    tokens.add(Token(i, i + res.length, res.source,
        expression: e.expression, reading: e.reading, wordId: e.wordId, pos: posTags(e), rank: e.frequencyRank()));
    i += res.length;
  }
  return tokens;
}

bool _isKatakana(int c) => (c >= 0x30A1 /*ァ*/ && c <= 0x30FA /*ヺ*/) || c == 0x30FC /*ー*/;

int _katakanaRunEnd(String text, int i) {
  var j = i;
  while (j < text.length && _isKatakana(text.codeUnitAt(j))) {
    j++;
  }
  return j > i + 1 ? j : i + 1;
}

final _posRe = RegExp(r'^(n|n-.*|v.*|adj.*|adv.*|pn|prt|conj|int|aux.*|cop.*|exp|pref|suf|ctr|num|unc)$');
const _rareTags = {'arch', 'obs', 'obsc', 'rare', 'dated'};

Set<String> _tags(TermEntry e) => {
      for (final (tags, _) in e.senses) ...tags.split(RegExp(r'\s+')).where((t) => t.isNotEmpty),
    };

/// Part-of-speech tags only (drops usage notes like uk, col, arch and field tags).
Set<String> posTags(TermEntry e) => _tags(e).where(_posRe.hasMatch).toSet();

bool _plausible(LookupResult r, int i, String text) {
  final end = i + r.length;
  if (end < text.length && _isKatakana(text.codeUnitAt(end)) && _isKatakana(text.codeUnitAt(end - 1))) {
    return false; // would cut a katakana word in half
  }
  final e = r.entry;
  if (allKana(r.source) && hasKanji(e.expression)) {
    final rank = e.frequencyRank();
    // Plain kana matching a rare kanji word by its reading (うか → 羽化, では → 出端).
    if (!_tags(e).contains('uk') && (rank == null || rank > 10000)) return false;
  }
  return true;
}

/// Choose the segmentation at position i from the lookup results (best first).
LookupResult? _pick(List<LookupResult> results, String text, int i) {
  final ok = results.where((r) => _plausible(r, i, text)).toList();
  if (ok.isEmpty) return null;
  // Archaic/obsolete readings only if nothing else fits (すか, ちゃん → 父). Stable: keeps best-first order.
  stableSort(ok, (a, b) {
    final ra = _tags(a.entry).intersection(_rareTags).isNotEmpty ? 1 : 0;
    final rb = _tags(b.entry).intersection(_rareTags).isNotEmpty ? 1 : 0;
    return ra.compareTo(rb);
  });
  for (final r in ok) {
    if (!posTags(r.entry).contains('exp')) return r;
  }
  return ok.first;
}

/// Parts of speech that are grammar rather than vocabulary.
const grammarPos = {'int', 'prt', 'conj', 'aux', 'aux-v', 'aux-adj', 'cop', 'cop-da', 'pn'};
const commonRank = 300; // the ~300 most frequent words are assumed known (mostly grammar and greetings)

/// Whether a token counts as a vocabulary word (for highlighting, coverage and i+1).
bool isVocabulary(Token t) {
  if (t.expression.isEmpty || skipWords.contains(t.expression)) return false;
  final kanaOnly = allKana(t.text);
  if (kanaOnly && t.pos.isEmpty) return false; // kana fragments with no part of speech (があ…)
  if (kanaOnly && (t.text.length == 1 || t.pos.intersection(grammarPos).isNotEmpty)) return false; // あ, うん, かしら…
  if (t.pos.isNotEmpty && grammarPos.containsAll(t.pos)) return false; // purely grammatical even in kanji (又, 及び…)
  if (kanaOnly && t.pos.isNotEmpty && {...grammarPos, 'exp'}.containsAll(t.pos)) return false; // kana set phrases
  if (t.rank != null && t.rank! <= commonRank) return false;
  return true;
}

/// Song lyrics (♪…) shouldn't count towards coverage / i+1.
bool isSongLine(String text) => text.contains('♪') || text.contains('♫');
