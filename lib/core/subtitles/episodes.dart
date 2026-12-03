// Episode numbers, show names, subtitle-file matching and OP/ED chapters.
// Port of the discovery/chapter parts of desktop app/subtitles/loader.py, working on file names (TorBox file
// lists) instead of local folders.
import 'pyre.dart';

const subExts = {'.srt', '.ass', '.ssa', '.vtt'};

final _crc = RegExp(r'\[[0-9A-Fa-f]{8}\]');
final _noise = pyRe(r'\b(1080|720|480|2160)p\b|\bx26[45]\b|\b10.?bits?\b', caseSensitive: false);
final _epPatterns = [
  pyRe(r'S\d{1,2}E(\d{1,4})', caseSensitive: false),
  pyRe(r'第(\d{1,4})[話回]'),
  pyRe(r'\bEP?\.?\s?(\d{1,4})\b', caseSensitive: false),
  pyRe(r'\s-\s(\d{1,4})(?:v\d)?\b'),
  pyRe(r'(?<![\dx])(\d{2,3})(?![\dpx])'),
];

int? episodeNumber(String name) {
  var stem = name.replaceAll(_crc, ''); // CRC tags
  stem = stem.replaceAll(_noise, '');
  for (final p in _epPatterns) {
    final m = p.firstMatch(stem);
    if (m != null) return pyInt(m.group(1)!);
  }
  return null;
}

final _brackets = RegExp(r'\[[^\]]*\]|\([^)]*\)');
final _epTail = pyRe(r'\b(S\d+E\d+|S\d+\b|Season\s*\d+|EP?\s?\d+|第\d+[話回]).*$', caseSensitive: false);
final _dashNum = pyRe(r'\s-\s\d{1,4}\b.*$');
final _leadingNum = pyRe(r'^\d+\.\s*');
final _hasLetters = RegExp('[A-Za-z぀-鿿]');

String cleanShowName(String name) {
  var t = name.replaceAll(_brackets, ' ');
  t = t.replaceFirst(_epTail, '');
  t = t.replaceFirst(_dashNum, '');
  t = t.replaceFirst(_leadingNum, '');
  t = t.replaceAll(RegExp(r'[._]+'), ' ');
  return pyStrip(t.replaceAll(RegExp(r'\s+'), ' '), ' -+');
}

/// Best-effort series title from candidate names, best first (file stem, subtitle stem, folder, torrent name).
String guessShowName(List<String> candidates) {
  for (final c in candidates) {
    final name = cleanShowName(c);
    if (name.length >= 3 && _hasLetters.hasMatch(name)) return name;
  }
  return candidates.isEmpty ? '' : candidates.first;
}

String fileStem(String path) {
  final base = baseName(path);
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

String fileExt(String path) {
  final base = baseName(path);
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(dot).toLowerCase() : '';
}

String baseName(String path) {
  final i = path.replaceAll('\\', '/').lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

String dirName(String path) {
  final p = path.replaceAll('\\', '/');
  final i = p.lastIndexOf('/');
  return i < 0 ? '' : p.substring(0, i);
}

class SubtitleCandidate {
  const SubtitleCandidate(this.path, this.language, this.score);
  final String path;
  final String language;
  final int score;
}

/// Subtitle files matching a video, best first: same stem (100), or same episode number in the same
/// folder (60) / elsewhere in the torrent (50). Like desktop find_external, over a list of paths.
List<SubtitleCandidate> matchSubtitles(String videoPath, Iterable<String> paths, String Function(String) guessLang) {
  final ep = episodeNumber(baseName(videoPath));
  final vStem = fileStem(videoPath).toLowerCase();
  final vDir = dirName(videoPath);
  final out = <SubtitleCandidate>[];
  for (final p in paths) {
    if (!subExts.contains(fileExt(p))) continue;
    var score = 0;
    if (fileStem(p).toLowerCase().startsWith(vStem)) {
      score = 100;
    } else if (ep != null && episodeNumber(baseName(p)) == ep) {
      score = dirName(p) == vDir ? 60 : 50;
    }
    if (score > 0) out.add(SubtitleCandidate(p, guessLang(baseName(p)), score));
  }
  // Stable, highest score first.
  final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])]
    ..sort((a, b) => b.$2.score != a.$2.score ? b.$2.score.compareTo(a.$2.score) : a.$1.compareTo(b.$1));
  return [for (final x in indexed) x.$2];
}

class Chapter {
  const Chapter(this.start, this.end, this.title);
  final int start; // ms
  final int end;
  final String title;

  /// 'op', 'ed', 'intro' (may contain dialogue), or '' for normal chapters.
  String get kind {
    final t = title.trim().toLowerCase();
    if (pyRe(r'^(op|opening|オープニング)\b').hasMatch(t) || t == 'op' || t == 'opening') return 'op';
    if (pyRe(r'^(ed|ending|outro|credits|エンディング|preview|next episode|予告)\b').hasMatch(t)) return 'ed';
    if (pyRe(r'^(intro|prologue|avant)\b').hasMatch(t)) return 'intro';
    return '';
  }
}

/// The skippable part of an OP/ED/intro chapter. OP/ED chapters are skipped whole. An "Intro" chapter often
/// holds a cold open followed by the opening song, so only the stretch after its last subtitle line is skipped
/// (if ≥ 30 s).
(int, int)? songRegion(Chapter ch, List<(int, int)> lineSpans) {
  if (ch.kind == 'op' || ch.kind == 'ed') return (ch.start, ch.end);
  if (ch.kind == 'intro') {
    final inside = [for (final (s, e) in lineSpans) if (ch.start <= s && s < ch.end) e];
    final start = inside.isNotEmpty ? inside.reduce((a, b) => a > b ? a : b) + 1000 : ch.start;
    if (ch.end - start >= 30000) return (start, ch.end);
  }
  return null;
}
