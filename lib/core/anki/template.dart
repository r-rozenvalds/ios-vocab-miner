// Field templates: "{placeholder}" substitution producing HTML that matches the hiyou cards.
// Port of desktop app/anki/template.py.
//
// One difference: cards go to AnkiMobile through its URL scheme, which downloads a field's media when the field
// value is a URL ending in an image/audio extension. So with [MediaMode.url] the media placeholders render the bare
// URL instead of <img src> / [sound:] (AnkiMobile turns it into those itself).
import '../dictionary/dictionary_db.dart';
import '../dictionary/kana.dart';
import '../dictionary/translator.dart';

const placeholders = [
  'expression', 'reading', 'furigana', 'explanation', 'glossary', 'glossary-first', 'stars', //
  'sentence', 'sentence-plain', 'sentence-translation', 'screenshot', 'word-audio', 'sentence-audio', //
  'source', 'timestamp', 'pitch', 'frequency',
];

const hiyouFields = {
  'Front target word': '{expression}',
  'Front sentence': '{sentence}',
  'Back translation': '{sentence-translation}',
  'Back explanation': '{explanation}',
  'Back-Image': '{screenshot}',
  'Back-audio': '{word-audio}',
  'Back-audio-example': '{sentence-audio}',
};

enum MediaMode {
  /// Anki media file names: <img src="x.jpg">, [sound:x.wav] (desktop / AnkiConnect).
  ankiFile,

  /// Bare URLs that AnkiMobile downloads (addnote URL scheme).
  url,
}

class CardData {
  CardData({
    required this.entry,
    required this.sentence,
    required this.wordStart,
    required this.wordLen,
    this.translation = '',
    this.screenshot = '',
    this.wordAudio = '',
    this.sentenceAudio = '',
    this.source = '',
    this.timestampMs = 0,
    this.extra = const {},
  });
  final TermEntry entry;
  final String sentence; // plain text, "\n" = line break
  final int wordStart; // offset of the matched word in sentence
  final int wordLen;
  final String translation;
  final String screenshot; // file name or URL, per MediaMode
  final String wordAudio;
  final String sentenceAudio;
  final String source;
  final int timestampMs;
  final Map<String, String> extra;
}

String _esc(String s) => htmlEscape(s, quote: false);

String sentenceHtml(String sentence, int start, int length) {
  final end = (start + length).clamp(0, sentence.length);
  final s = start.clamp(0, sentence.length);
  final word = sentence.substring(s, end);
  final out = _esc(sentence.substring(0, s)) + (word.isNotEmpty ? '<strong>${_esc(word)}</strong>' : '') + _esc(sentence.substring(end));
  return out.replaceAll('\n', '<br>');
}

String glossaryHtml(TermEntry e) => e.senses.map((s) => '<p>∙ ${_esc(s.$2.join('; '))}</p>').join();

String explanationHtml(TermEntry e) {
  var head = _esc(e.expression);
  if (e.reading.isNotEmpty && e.reading != e.expression) head += ' (${_esc(e.reading)})';
  final stars = frequencyStars(e);
  if (stars > 0) head += ' ${'★' * stars}';
  return '<p>$head</p>${glossaryHtml(e)}';
}

String formatTimestamp(int ms) {
  final s = (ms < 0 ? 0 : ms) ~/ 1000;
  String two(int v) => v.toString().padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
}

Map<String, String> values(CardData card, {MediaMode media = MediaMode.ankiFile}) {
  final e = card.entry;
  String img(String f) => f.isEmpty ? '' : (media == MediaMode.url ? f : '<img src="$f">');
  String snd(String f) => f.isEmpty ? '' : (media == MediaMode.url ? f : '[sound:$f]');
  return {
    'expression': _esc(e.expression),
    'reading': _esc(e.reading),
    'furigana': _esc(furiganaAnki(e.expression, e.reading)),
    'explanation': explanationHtml(e),
    'glossary': glossaryHtml(e),
    'glossary-first': e.senses.isNotEmpty ? _esc(e.senses.first.$2.join('; ')) : '',
    'stars': '★' * frequencyStars(e),
    'sentence': sentenceHtml(card.sentence, card.wordStart, card.wordLen),
    'sentence-plain': _esc(card.sentence).replaceAll('\n', '<br>'),
    'sentence-translation': _esc(card.translation).replaceAll('\n', ' '),
    'screenshot': img(card.screenshot),
    'word-audio': snd(card.wordAudio),
    'sentence-audio': snd(card.sentenceAudio),
    'source': _esc(card.source),
    'timestamp': formatTimestamp(card.timestampMs),
    'pitch': e.pitches.map((p) => '[$p]').join(', '),
    'frequency': (e.frequencyRank() ?? 0) == 0 ? '' : '${e.frequencyRank()}', // Python: rank or "" (0 is falsy)
    ...card.extra,
  };
}

final _ph = RegExp(r'\{([a-z\-]+)\}');

String render(String template, Map<String, String> vals) =>
    template.replaceAllMapped(_ph, (m) => vals[m.group(1)!] ?? m.group(0)!);

Map<String, String> renderFields(Map<String, String> mapping, CardData card, {MediaMode media = MediaMode.ankiFile}) {
  final vals = values(card, media: media);
  return {for (final e in mapping.entries) e.key: render(e.value, vals)};
}
