// Read-only access to the dictionary database built by the desktop importer (same schema).
// Port of desktop app/dictionary/db.py (lookup part only; importing happens at build time).
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

class TermRow {
  const TermRow(this.dictionary, this.expression, this.reading, this.defTags, this.rules, this.score, this.glossary,
      this.sequence, this.termTags);
  final String dictionary;
  final String expression;
  final String reading;
  final String defTags;
  final String rules;
  final int score;
  final List<String> glossary;
  final int sequence;
  final String termTags;
}

class Frequency {
  const Frequency(this.dictionary, this.value, this.display);
  final String dictionary;
  final int value;
  final String display;
}

/// Identifies a word across its spellings: (dictionary title, JMdict sequence).
typedef WordId = (String, int);

/// All senses of one word (grouped by dictionary + sequence).
class TermEntry {
  TermEntry({
    required this.expression,
    required this.reading,
    required this.dictionary,
    required this.rules,
    required this.termTags,
    this.score = 0,
    this.sequence = 0,
  });
  final String expression;
  final String reading;
  final String dictionary;
  final String rules;
  final String termTags;
  final List<(String, List<String>)> senses = []; // (pos tags, glosses)
  final List<Frequency> frequencies = [];
  final List<int> pitches = [];
  int score;
  final int sequence; // JMdict entry id: the same for every spelling of a word

  WordId? get wordId => sequence != 0 ? (dictionary, sequence) : null;

  int? frequencyRank() => frequencies.isEmpty ? null : frequencies.map((f) => f.value).reduce((a, b) => a < b ? a : b);
}

typedef MetaRow = (String dictionary, String expression, String mode, Object? data);

class DictionaryDB {
  DictionaryDB(this.path) : _db = sqlite3.open(path, mode: OpenMode.readOnly);
  final String path;
  final Database _db;

  void close() => _db.close();

  bool isEmpty() => _db.select('SELECT 1 FROM terms LIMIT 1').isEmpty;

  List<Map<String, Object?>> dictionaries() => [
        for (final r in _db.select('SELECT id, title, revision, priority, enabled FROM dictionaries ORDER BY priority DESC, id'))
          {for (final c in r.keys) c: r[c]},
      ];

  List<TermRow> lookupTerms(List<String> keys) {
    if (keys.isEmpty) return const [];
    final uniq = dedupe(keys);
    final ph = List.filled(uniq.length, '?').join(',');
    final rows = _db.select('''
      SELECT d.title, t.expression, t.reading, t.def_tags, t.rules, t.score, t.glossary, t.sequence, t.term_tags
      FROM terms t JOIN dictionaries d ON d.id = t.dict_id
      WHERE d.enabled = 1 AND (t.expression IN ($ph) OR t.reading IN ($ph))
      ORDER BY d.priority DESC, t.score DESC''', [...uniq, ...uniq]);
    return [
      for (final r in rows)
        TermRow(
          r.columnAt(0) as String,
          r.columnAt(1) as String,
          r.columnAt(2) as String,
          (r.columnAt(3) as String?) ?? '',
          (r.columnAt(4) as String?) ?? '',
          (r.columnAt(5) as int?) ?? 0,
          (jsonDecode(r.columnAt(6) as String) as List).cast<String>(),
          (r.columnAt(7) as int?) ?? 0,
          (r.columnAt(8) as String?) ?? '',
        ),
    ];
  }

  List<MetaRow> lookupMeta(List<String> expressions) {
    if (expressions.isEmpty) return const [];
    final ph = List.filled(expressions.length, '?').join(',');
    final rows = _db.select('''
      SELECT d.title, m.expression, m.mode, m.data FROM term_meta m
      JOIN dictionaries d ON d.id = m.dict_id
      WHERE d.enabled = 1 AND m.expression IN ($ph)''', expressions);
    return [
      for (final r in rows)
        (r.columnAt(0) as String, r.columnAt(1) as String, r.columnAt(2) as String, jsonDecode(r.columnAt(3) as String)),
    ];
  }

  /// Map each term to the word ids it is a spelling of.
  ///
  /// A kana-only term also matches entries by reading, but only when that reading belongs to a single word
  /// (so a known かえる doesn't mark every homophone as known).
  Map<String, Set<WordId>> wordIds(List<String> terms) {
    final out = <String, Set<WordId>>{};
    for (var i = 0; i < terms.length; i += 400) {
      final chunk = terms.sublist(i, i + 400 > terms.length ? terms.length : i + 400);
      final ph = List.filled(chunk.length, '?').join(',');
      final rows = _db.select('''
        SELECT d.title, t.expression, t.reading, t.sequence FROM terms t
        JOIN dictionaries d ON d.id = t.dict_id
        WHERE t.sequence != 0 AND (t.expression IN ($ph) OR t.reading IN ($ph))''', [...chunk, ...chunk]);
      final byReading = <String, Set<WordId>>{};
      for (final r in rows) {
        final id = (r.columnAt(0) as String, r.columnAt(3) as int);
        out.putIfAbsent(r.columnAt(1) as String, () => {}).add(id);
        byReading.putIfAbsent(r.columnAt(2) as String, () => {}).add(id);
      }
      for (final term in chunk) {
        final br = byReading[term];
        if (!out.containsKey(term) && br != null && br.length == 1) out[term] = {...br};
      }
    }
    return out;
  }

  bool exists(String key) =>
      _db.select('SELECT 1 FROM terms WHERE expression=? OR reading=? LIMIT 1', [key, key]).isNotEmpty;
}

/// Deduplicate while keeping first-seen order (Python's list(dict.fromkeys(xs))).
List<T> dedupe<T>(Iterable<T> xs) => <T>{...xs}.toList();
