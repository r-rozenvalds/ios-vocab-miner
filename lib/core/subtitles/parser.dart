// SRT / ASS / SSA / VTT parsing, matching what the desktop app gets from pysubs2 + loader.parse_subs.
// Desktop: app/subtitles/loader.py (clean_text, parse_subs, guess_language, load_file) on top of pysubs2.
import 'dart:convert';

import 'model.dart';
import 'pyre.dart';

/// One event as pysubs2 represents it (SubStation text with override tags).
class RawEvent {
  RawEvent(this.start, this.end, this.text, {this.isComment = false});
  final int start;
  final int end;
  final String text; // SubStation markup: {\i1}, \N, \h …
  final bool isComment;

  /// pysubs2 SSAEvent.plaintext
  String get plaintext =>
      text.replaceAll(_overrideSeq, '').replaceAll(r'\h', ' ').replaceAll(r'\n', '\n').replaceAll(r'\N', '\n');
}

final _overrideSeq = RegExp(r'\{[^}]*\}');

// ------------------------------------------------------------------------------------------- decoding

/// Text of a subtitle file: UTF-8 (with or without BOM) or UTF-16 with BOM.
/// The desktop app falls back to cp932 (Shift-JIS) for undecodable files; Dart has no cp932 codec, so such
/// files decode with replacement characters for now.
String decodeSubtitleBytes(List<int> bytes) {
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
    final le = bytes[0] == 0xFF;
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(le ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1]);
    }
    return String.fromCharCodes(units);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

// ------------------------------------------------------------------------------------------- formats

/// Like pysubs2.load: the format is detected from the content, not the file name.
List<RawEvent> parseRawEvents(String content) {
  final head = content.trimLeft();
  if (head.startsWith('WEBVTT')) return _parseSrtLike(content, vtt: true);
  if (_isSubStation(content)) return _parseSubStation(content);
  return _parseSrtLike(content, vtt: false);
}

bool _isSubStation(String content) =>
    content.contains('[Script Info]') || content.contains('[V4+ Styles]') || content.contains('[V4 Styles]') ||
    RegExp(r'^(Dialogue|Comment):', multiLine: true).hasMatch(content) && content.contains('[Events]');

final _srtStamp = RegExp(r'(\d{1,2}):(\d{1,2}):(\d{1,2})[.,](\d{1,3})');
final _vttStamp = RegExp(r'(\d{0,4}:)?(\d{2}):(\d{2})\.(\d{2,3})');

/// pysubs2 SubripFormat/WebVTTFormat.from_file.
List<RawEvent> _parseSrtLike(String content, {required bool vtt}) {
  final stampRe = vtt ? _vttStamp : _srtStamp;
  final timestamps = <(int, int)>[];
  final following = <List<String>>[];
  for (final line in _linesKeepEnds(content)) {
    final stamps = stampRe.allMatches(line).toList();
    if (stamps.length == 2) {
      timestamps.add((_stampMs(stamps[0], vtt), _stampMs(stamps[1], vtt)));
      following.add([]);
    } else if (timestamps.isNotEmpty) {
      following.last.add(line);
    }
  }
  return [
    for (var i = 0; i < timestamps.length; i++) RawEvent(timestamps[i].$1, timestamps[i].$2, _prepareSrtText(following[i])),
  ];
}

int _stampMs(RegExpMatch m, bool vtt) {
  if (vtt) {
    final h = (m.group(1) ?? '').isEmpty ? 0 : int.parse(m.group(1)!.replaceAll(':', ''));
    // pysubs2 passes the fraction digits straight through as milliseconds (".50" -> 50 ms).
    return h * 3600000 + int.parse(m.group(2)!) * 60000 + int.parse(m.group(3)!) * 1000 + int.parse(m.group(4)!);
  }
  final frac = m.group(4)!;
  var pow = 1;
  for (var i = frac.length; i < 3; i++) {
    pow *= 10;
  }
  return int.parse(m.group(1)!) * 3600000 + int.parse(m.group(2)!) * 60000 + int.parse(m.group(3)!) * 1000 + int.parse(frac) * pow;
}

final _numeric = RegExp(r'^[0-9\uFF10-\uFF19]+$');

String _prepareSrtText(List<String> lines) {
  // Strip the next subtitle's number if present.
  if (lines.length >= 2 && lines[lines.length - 2].trim().isEmpty && _numeric.hasMatch(lines.last.trim())) {
    lines = lines.sublist(0, lines.length - 2);
  }
  var s = lines.join().trim();
  for (final (tag, code) in const [('i', 'i'), ('s', 's'), ('u', 'u'), ('b', 'b')]) {
    s = s.replaceAll(RegExp('< *$tag *>'), '{\\${code}1}').replaceAll(RegExp('< */ *$tag *>'), '{\\${code}0}');
  }
  s = s.replaceAll(RegExp(r'< */? *[a-zA-Z][^>]*>'), ''); // strip other HTML tags
  return s.replaceAll('\n', r'\N');
}

/// Lines including their "\n" terminators, like iterating a Python text file (universal newlines).
Iterable<String> _linesKeepEnds(String content) sync* {
  final norm = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  var start = 0;
  while (start < norm.length) {
    final nl = norm.indexOf('\n', start);
    if (nl < 0) {
      yield norm.substring(start);
      return;
    }
    yield norm.substring(start, nl + 1);
    start = nl + 1;
  }
}

final _subStationStamp = RegExp(r'^(\d{1,2}):(\d{1,2}):(\d{1,2})[.,](\d{1,3})');
final _subStationShort = RegExp(r'^(\d{1,2}):(\d{2}):(\d{2})');

/// pysubs2 SubstationFormat.from_file (events only). Field order is fixed, as in pysubs2; the Format line is ignored.
List<RawEvent> _parseSubStation(String content) {
  final out = <RawEvent>[];
  for (var line in _linesKeepEnds(content)) {
    line = line.trim();
    if (!(line.startsWith('Dialogue:') || line.startsWith('Comment:'))) continue;
    final colon = line.indexOf(':');
    final type = line.substring(0, colon);
    final rest = line.substring(colon + 1).trim();
    final fields = _splitN(rest, ',', 9); // 10 fields: layer,start,end,style,name,ml,mr,mv,effect,text
    if (fields.length < 10) continue;
    final start = _subStationTime(fields[1]), end = _subStationTime(fields[2]);
    if (start == null || end == null) continue; // pysubs2 raises; skip the line instead
    out.add(RawEvent(start, end, fields[9], isComment: type == 'Comment'));
  }
  return out;
}

int? _subStationTime(String value) {
  value = value.trim();
  var sign = 1;
  if (value.startsWith('-')) {
    value = value.substring(1);
    sign = -1;
  }
  final m = _subStationStamp.firstMatch(value);
  if (m != null) return sign * _stampMs(m, false);
  final s = _subStationShort.firstMatch(value);
  if (s != null) return sign * (int.parse(s.group(1)!) * 3600000 + int.parse(s.group(2)!) * 60000 + int.parse(s.group(3)!) * 1000);
  return null;
}

/// Python str.split(sep, maxsplit).
List<String> _splitN(String s, String sep, int maxSplit) {
  final out = <String>[];
  var start = 0;
  while (out.length < maxSplit) {
    final i = s.indexOf(sep, start);
    if (i < 0) break;
    out.add(s.substring(start, i));
    start = i + sep.length;
  }
  out.add(s.substring(start));
  return out;
}

/// pysubs2 SSAEvent.is_drawing: any text fragment rendered with \pN (N > 0) active.
bool isDrawing(String text) {
  var drawing = false;
  for (final m in _overrideSeq.allMatches(text)) {
    for (final tag in RegExp(r'\\[ibusp][0-9]|\\r[a-zA-Z_0-9 ]*').allMatches(m.group(0)!)) {
      final t = tag.group(0)!;
      if (t.startsWith(r'\r')) {
        // \r resets to the line style; \rName to a named style (only if it exists: not tracked here).
        if (t == r'\r') drawing = false;
      } else if (t[1] == 'p') {
        drawing = int.parse(t.substring(2)) > 0;
      }
    }
    if (drawing) return true;
  }
  return false;
}

// ------------------------------------------------------------------------------------------- loader.py

final _bidiRe = RegExp(r'[\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]');
final _htmlTagRe = RegExp(r'</?[a-zA-Z][^>]*>');
final _assTagRe = RegExp(r'\{\\[^}]*\}');
final _speakerRe = RegExp(r'^\s*[（(][^（）()\n]{1,15}[）)]\s*');

String cleanText(String text, {bool stripSpeakers = true}) {
  text = htmlUnescape(text).replaceAll(_bidiRe, '');
  text = text.replaceAll(_htmlTagRe, ''); // stray <i>, <font> tags in SRT
  text = text.replaceAll(_assTagRe, ''); // ASS override tags
  final lines = <String>[];
  for (var ln in text.replaceAll(r'\N', '\n').replaceAll(r'\n', '\n').split('\n')) {
    ln = ln.replaceAll(r'\h', ' ').trim();
    if (stripSpeakers) ln = ln.replaceFirst(_speakerRe, '').trim();
    if (ln.isNotEmpty) lines.add(ln);
  }
  return lines.join('\n');
}

/// Lines from pysubs2 events: drop comments/drawings, clean text, merge events with identical timing.
List<SubLine> parseSubs(List<RawEvent> events, {bool stripSpeakers = true}) {
  final lines = <SubLine>[];
  for (final ev in events) {
    if (ev.isComment || isDrawing(ev.text) || ev.text.contains(r'\p1')) continue;
    final text = cleanText(ev.plaintext, stripSpeakers: stripSpeakers);
    if (text.isEmpty) continue;
    // ASS often splits one line into several events with the same timing.
    if (lines.isNotEmpty && lines.last.start == ev.start && lines.last.end == ev.end) {
      if (!lines.last.text.contains(text)) lines.last.text += '\n$text';
      continue;
    }
    lines.add(SubLine(lines.length, ev.start, ev.end, text));
  }
  return lines;
}

final _jaRe = RegExp(r'[\u3040-\u30FF\u4E00-\u9FFF]');
final _jaName = pyRe(r'[._\-\[ ](ja|jp|jpn|japanese)[._\-\] ]');
final _enName = pyRe(r'[._\-\[ ](en|eng|english)[._\-\] ]');

String guessLanguage(String fileName, [List<SubLine>? lines]) {
  final name = fileName.toLowerCase();
  if (_jaName.hasMatch(name)) return 'ja';
  if (_enName.hasMatch(name)) return 'en';
  if (lines != null && lines.isNotEmpty) {
    final sample = lines.take(50).map((l) => l.text).join();
    if (sample.isNotEmpty && _jaRe.allMatches(sample).length / sample.length > 0.2) return 'ja';
    return 'en';
  }
  return '';
}

/// load_file: a subtitle file's bytes -> SubTrack.
SubTrack loadSubtitleFile(List<int> bytes, String fileName, {bool stripSpeakers = true, String language = '', String source = ''}) {
  final lines = parseSubs(parseRawEvents(decodeSubtitleBytes(bytes)), stripSpeakers: stripSpeakers);
  return SubTrack(lines,
      language: language.isNotEmpty ? language : guessLanguage(fileName, lines), title: fileName, source: source.isNotEmpty ? source : fileName);
}

// ------------------------------------------------------------------------------------------- html.unescape

final _entityRe = RegExp(r'&(#[0-9]+;?|#[xX][0-9a-fA-F]+;?|[a-zA-Z][a-zA-Z0-9]*;)');
const _named = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': '\u00A0', 'hellip': '…', 'mdash': '—',
  'ndash': '–', 'lsquo': '‘', 'rsquo': '’', 'ldquo': '“', 'rdquo': '”', 'copy': '©', 'reg': '®', 'trade': '™',
  'shy': '\u00AD', 'zwnj': '\u200C', 'zwj': '\u200D', 'lrm': '\u200E', 'rlm': '\u200F', 'middot': '·', 'times': '×',
};

/// Python html.unescape for numeric references and the common named entities.
String htmlUnescape(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(_entityRe, (m) {
    final body = m.group(1)!;
    if (body.startsWith('#')) {
      final digits = body.endsWith(';') ? body.substring(1, body.length - 1) : body.substring(1);
      final code = digits.startsWith('x') || digits.startsWith('X') ? int.tryParse(digits.substring(1), radix: 16) : int.tryParse(digits);
      if (code == null || code == 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) return '�';
      return String.fromCharCode(code);
    }
    return _named[body.substring(0, body.length - 1)] ?? m.group(0)!;
  });
}
