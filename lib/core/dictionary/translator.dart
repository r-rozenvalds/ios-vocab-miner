// Find dictionary entries for the text at a position (Yomitan-style scanning).
// Port of desktop app/dictionary/translator.py.
import 'deinflect.dart';
import 'dictionary_db.dart';
import 'kana.dart';

const int maxScan = 16;

class LookupResult {
  LookupResult(this.entry, this.source, this.deinflected, this.trace);
  final TermEntry entry;
  final String source; // the text as it appeared (e.g. 食べなかった)
  final String deinflected; // the dictionary-form key that matched (e.g. 食べる)
  final List<String> trace; // e.g. [negative, -た]
  int get length => source.length;
}

/// The run of Japanese text starting at [start] (at most [maxLen] chars).
String scanText(String text, int start, {int maxLen = maxScan}) {
  var end = start;
  while (end < text.length && end - start < maxLen && (isJapaneseCode(text.codeUnitAt(end)) || 'ー々'.contains(text[end]))) {
    end++;
  }
  return text.substring(start, end);
}

class _Group {
  _Group(this.rank, this.source, this.d);
  (int, int) rank;
  String source;
  Deinflection d;
  // Keyed by (expression, reading, score, glossary) like the desktop dict, insertion-ordered.
  final Map<String, (TermRow, String)> rows = {};
}

bool _rankGreater((int, int) a, (int, int) b) => a.$1 != b.$1 ? a.$1 > b.$1 : a.$2 > b.$2;

class Translator {
  Translator(this.db, this.deinflector);
  final DictionaryDB db;
  final Deinflector deinflector;
  final _cache = Lru<String, List<LookupResult>>(4096);

  /// All entries matching a prefix of [text], best first (longest match first).
  List<LookupResult> findTerms(String text) {
    final t = text.length > maxScan ? text.substring(0, maxScan) : text;
    return _cache.getOrPut(t, () => _find(t));
  }

  (int, LookupResult?) bestLength(String text) {
    final res = findTerms(text);
    return res.isEmpty ? (0, null) : (res.first.length, res.first);
  }

  void clearCache() => _cache.clear();

  List<LookupResult> _find(String text) {
    final candidates = <(String, Deinflection)>[];
    for (var n = text.length; n > 0; n--) {
      final prefix = text.substring(0, n);
      for (final v in {prefix, kataToHira(prefix)}) {
        for (final d in deinflector.deinflect(v)) {
          candidates.add((prefix, d));
        }
      }
    }
    if (candidates.isEmpty) return const [];

    final keys = dedupe(candidates.map((c) => c.$2.text));
    final rows = <TermRow>[];
    for (var i = 0; i < keys.length; i += 400) {
      rows.addAll(db.lookupTerms(keys.sublist(i, i + 400 > keys.length ? keys.length : i + 400)));
    }
    if (rows.isEmpty) return const [];
    final byKey = <String, List<TermRow>>{};
    for (final r in rows) {
      byKey.putIfAbsent(r.expression, () => []).add(r);
      if (r.reading != r.expression) byKey.putIfAbsent(r.reading, () => []).add(r);
    }

    final groups = <String, _Group>{}; // insertion-ordered like the Python dict
    for (final (prefix, d) in candidates) {
      for (final r in byKey[d.text] ?? const <TermRow>[]) {
        if (!Deinflector.matches(d.conditions, deinflector.posFlags(r.rules))) continue;
        final gkey = r.sequence != 0 ? '${r.dictionary}\u0000${r.sequence}' : '${r.dictionary}\u0000${r.expression}\u0000${r.reading}\u0001';
        var g = groups[gkey];
        final rank = (prefix.length, -d.trace.length);
        if (g == null || _rankGreater(rank, g.rank)) {
          // Python replaces the dict entry (keeping its position) with a fresh group.
          g = groups[gkey] = _Group(rank, prefix, d);
        }
        if (rank == g.rank) {
          g.rows['${r.expression}\u0000${r.reading}\u0000${r.score}\u0000${r.glossary.join('\u0002')}'] = (r, d.text);
        }
      }
    }

    final results = <(bool, LookupResult)>[];
    for (final g in groups.values) {
      final rowsG = g.rows.values.toList();
      _stableSort(rowsG, (a, b) => b.$1.score.compareTo(a.$1.score));
      final exact = rowsG.where((x) => x.$1.expression == x.$2).toList();
      final head = (exact.isNotEmpty ? exact : rowsG).first.$1;
      final entry = TermEntry(
        expression: head.expression,
        reading: head.reading,
        dictionary: head.dictionary,
        rules: head.rules,
        termTags: head.termTags,
        score: rowsG.map((x) => x.$1.score).reduce((a, b) => a > b ? a : b),
        sequence: head.sequence,
      );
      final seen = <String>{};
      for (final (r, _) in rowsG) {
        if (r.expression != head.expression || r.reading != head.reading) continue;
        final gl = r.glossary.join('\u0002');
        if (!seen.add(gl)) continue;
        entry.senses.add((r.defTags, List.of(r.glossary)));
      }
      if (entry.senses.isEmpty) entry.senses.add((head.defTags, List.of(head.glossary)));
      results.add((exact.isNotEmpty, LookupResult(entry, g.source, g.d.text, List.of(g.d.trace))));
    }

    _attachMeta([for (final r in results) r.$2]);
    _stableSort(results, (a, b) {
      final ra = a.$2, rb = b.$2;
      var c = rb.length.compareTo(ra.length);
      if (c != 0) return c;
      c = ra.trace.length.compareTo(rb.trace.length);
      if (c != 0) return c;
      c = (a.$1 ? 0 : 1).compareTo(b.$1 ? 0 : 1);
      if (c != 0) return c;
      final ka = _rankKey(ra.entry), kb = _rankKey(rb.entry);
      c = ka.$1.compareTo(kb.$1);
      if (c != 0) return c;
      c = ka.$2.compareTo(kb.$2);
      if (c != 0) return c;
      return rb.entry.score.compareTo(ra.entry.score);
    });
    return List.unmodifiable(results.map((r) => r.$2));
  }

  void _attachMeta(List<LookupResult> results) {
    final exprs = dedupe(results.map((r) => r.entry.expression));
    final meta = db.lookupMeta(exprs);
    for (final r in results) {
      for (final (title, expr, mode, data) in meta) {
        if (expr != r.entry.expression) continue;
        if (data is Map && data.containsKey('reading') && data['reading'] != r.entry.reading) continue;
        if (mode == 'freq') {
          final f = parseFreq(title, data);
          if (f != null) r.entry.frequencies.add(f);
        } else if (mode == 'pitch' && data is Map) {
          for (final p in (data['pitches'] as List?) ?? const []) {
            final pos = p is Map ? p['position'] : null;
            if (pos is int && !r.entry.pitches.contains(pos)) r.entry.pitches.add(pos);
          }
        }
      }
    }
  }
}

/// Sort key: frequency rank if a frequency dictionary knows the word, else JMdict priority stars.
(int, int) _rankKey(TermEntry e) {
  final rank = e.frequencyRank();
  return rank != null ? (rank, 0) : (1000000000, -frequencyStars(e));
}

Frequency? parseFreq(String title, Object? data) {
  if (data is Map && data.containsKey('frequency')) data = data['frequency'];
  if (data is num) return Frequency(title, data.toInt(), '${data.toInt()}');
  if (data is String) {
    final m = RegExp(r'^[0-9]+').firstMatch(data);
    return m != null ? Frequency(title, int.parse(m.group(0)!), data) : null;
  }
  if (data is Map && data.containsKey('value')) {
    final v = (data['value'] as num).toInt();
    final disp = data.containsKey('displayValue') ? '${data['displayValue']}' : '${data['value']}';
    return Frequency(title, v, disp);
  }
  return null;
}

/// 0–5 stars, from frequency dictionaries if present, else JMdict priority tags.
int frequencyStars(TermEntry entry) {
  if (entry.frequencies.isNotEmpty) {
    final rank = entry.frequencies.map((f) => f.value).reduce((a, b) => a < b ? a : b);
    for (final (limit, stars) in const [(1500, 5), (5000, 4), (15000, 3), (30000, 2)]) {
      if (rank <= limit) return stars;
    }
    return 1;
  }
  final tags = entry.termTags.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  for (final t in tags) {
    final m = RegExp(r'^news([0-9]+)k$').firstMatch(t);
    if (m != null) {
      final n = int.parse(m.group(1)!);
      return n <= 3 ? 5 : n <= 8 ? 4 : n <= 15 ? 3 : 2;
    }
  }
  if (tags.any((t) => const {'⭐', 'ichi', 'spec', 'P'}.contains(t))) return 2;
  return 0;
}

/// Stable sort (Dart's List.sort isn't guaranteed stable; Python's is).
void _stableSort<T>(List<T> list, int Function(T, T) cmp) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = cmp(a.$2, b.$2);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}

void stableSort<T>(List<T> list, int Function(T, T) cmp) => _stableSort(list, cmp);
