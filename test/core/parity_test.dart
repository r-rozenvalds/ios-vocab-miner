// Compares the Dart port with the desktop Python implementation, using the expected results written by
// tools/export_fixtures.py.
//
//   flutter test test/core                       # mini dictionary (test/fixtures)
//   KAGAYAKU_FIXTURES=test/fixtures_full KAGAYAKU_DICT_DB=path/to/dictionary.db flutter test test/core
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/core/anki/template.dart';
import 'package:kagayaku_mobile/core/dictionary/deinflect.dart';
import 'package:kagayaku_mobile/core/dictionary/dictionary_db.dart';
import 'package:kagayaku_mobile/core/dictionary/kana.dart';
import 'package:kagayaku_mobile/core/dictionary/translator.dart';
import 'package:kagayaku_mobile/core/known.dart';
import 'package:kagayaku_mobile/core/subtitles/episodes.dart';
import 'package:kagayaku_mobile/core/subtitles/model.dart';
import 'package:kagayaku_mobile/core/subtitles/parser.dart';
import 'package:kagayaku_mobile/core/subtitles/sync.dart';
import 'package:kagayaku_mobile/core/subtitles/tokenizer.dart';

void main() {
  final dir = Platform.environment['KAGAYAKU_FIXTURES'] ?? 'test/fixtures';
  final file = File('$dir/expected.json');
  if (!file.existsSync()) {
    test('fixtures missing', () {}, skip: 'no $dir/expected.json');
    return;
  }
  final fx = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final dbPath = fx['db'] != null ? '$dir/${fx['db']}' : Platform.environment['KAGAYAKU_DICT_DB'];
  if (dbPath == null || !File(dbPath).existsSync()) {
    test('dictionary missing', () {}, skip: 'set KAGAYAKU_DICT_DB for $dir');
    return;
  }

  final deinflector = Deinflector.fromJson(File('assets/dictionary/ja_transforms.json').readAsStringSync());
  late DictionaryDB db;
  late Translator tr;
  setUpAll(() {
    db = DictionaryDB(dbPath);
    tr = Translator(db, deinflector);
  });
  tearDownAll(() => db.close());

  Map<String, Object?> entryJson(TermEntry e) => {
        'expression': e.expression,
        'reading': e.reading,
        'dictionary': e.dictionary,
        'rules': e.rules,
        'term_tags': e.termTags,
        'score': e.score,
        'sequence': e.sequence,
        'senses': [for (final s in e.senses) [s.$1, s.$2]],
        'frequencies': [for (final f in e.frequencies) [f.dictionary, f.value, f.display]],
        'pitches': e.pitches,
        'stars': frequencyStars(e),
        'rank': e.frequencyRank(),
      };

  Map<String, Object?> tokenJson(Token t) => {
        'start': t.start,
        'end': t.end,
        'text': t.text,
        'expression': t.expression,
        'reading': t.reading,
        'word_id': t.wordId == null ? null : [t.wordId!.$1, t.wordId!.$2],
        'pos': t.pos.toList()..sort(_pyCompare),
        'rank': t.rank,
        'vocab': isVocabulary(t),
      };

  group('deinflect', () {
    for (final c in (fx['deinflect'] as List).cast<Map<String, dynamic>>()) {
      test(c['input'], () {
        final got = [for (final d in deinflector.deinflect(c['input'] as String)) [d.text, d.conditions, d.trace]];
        expect(got, c['results']);
      });
    }
  });

  group('lookup', () {
    for (final c in (fx['lookup'] as List).cast<Map<String, dynamic>>()) {
      test(c['input'], () {
        final got = [
          for (final r in tr.findTerms(c['input'] as String))
            {'source': r.source, 'deinflected': r.deinflected, 'trace': r.trace, 'entry': entryJson(r.entry)},
        ];
        expect(got, c['results']);
      });
    }
  });

  group('tokenize', () {
    for (final c in (fx['tokenize'] as List).cast<Map<String, dynamic>>()) {
      test(c['text'], () {
        expect(isSongLine(c['text'] as String), c['song']);
        expect([for (final t in tokenize(tr, c['text'] as String)) tokenJson(t)], c['tokens']);
      });
    }
  });

  group('known words', () {
    final k = fx['known'] as Map<String, dynamic>;
    final known = KnownWords(Map<String, String>.from(k['by_term'] as Map));
    test('word ids and spread', () {
      final ids = db.wordIds(known.byTerm.keys.toList());
      final gotIds = {
        for (final e in ids.entries) e.key: (e.value.map((w) => [w.$1, w.$2]).toList()..sort((a, b) => _listCompare(a, b))),
      };
      expect(gotIds, k['word_ids']);
      known.byId = buildWordIds(db, known.byTerm);
      final byId = known.byId.entries.map((e) => [e.key.$1, e.key.$2, e.value]).toList()..sort(_listCompare);
      expect(byId, k['by_id']);
    });
    test('statuses', () {
      known.byId = buildWordIds(db, known.byTerm);
      known.mined.addAll((k['mined'] as List).cast<String>());
      for (final s in (k['statuses'] as List).cast<Map<String, dynamic>>()) {
        expect([for (final t in tokenize(tr, s['text'] as String)) known.tokenStatus(t)], s['status'], reason: s['text']);
      }
    });
    test('coverage', () {
      known.byId = buildWordIds(db, known.byTerm);
      known.mined.addAll((k['mined'] as List).cast<String>());
      final c = fx['coverage'] as Map<String, dynamic>;
      final sentences = (c['sentences'] as List).cast<String>();
      final track = SubTrack([for (var i = 0; i < sentences.length; i++) SubLine(i, i * 2000, i * 2000 + 1500, sentences[i])]);
      final toks = {for (var i = 0; i < track.lines.length; i++) i: tokenize(tr, track.lines[i].text)};
      final (counts, cov) = computeCoverage(track, toks, known, (l) => isSongLine(l.text));
      expect([for (var i = 0; i < sentences.length; i++) counts[i]], c['counts']);
      expect([cov.words, cov.known, cov.unknownUnique, cov.i1Lines], [c['words'], c['known'], c['unknown_unique'], c['i1_lines']]);
    });
  });

  group('template', () {
    for (final c in (fx['template'] as List).cast<Map<String, dynamic>>()) {
      test(c['input'], () {
        final r = tr.findTerms(c['input'] as String).first;
        final card = CardData(
            entry: r.entry,
            sentence: c['sentence'] as String,
            wordStart: c['start'] as int,
            wordLen: c['len'] as int,
            translation: 'A <test>\nline',
            screenshot: 'a.jpg',
            wordAudio: 'w.wav',
            source: 'Show & Co',
            timestampMs: 3725000);
        final mapping = {
          ...hiyouFields,
          'All': '{furigana}|{glossary-first}|{stars}|{sentence-plain}|{source}|{timestamp}|{pitch}|{frequency}|{reading}|{unknown}',
        };
        expect(renderFields(mapping, card), c['fields']);
      });
    }
    test('timestamps', () {
      for (final t in (fx['timestamps'] as List).cast<List>()) {
        expect(formatTimestamp(t[0] as int), t[1]);
      }
    });
  });

  if (fx['kana'] != null) {
    group('kana', () {
      final k = fx['kana'] as Map<String, dynamic>;
      test('conversions', () {
        for (final c in (k['kata_to_hira'] as List).cast<List>()) {
          expect(kataToHira(c[0] as String), c[1]);
        }
        for (final c in (k['hira_to_kata'] as List).cast<List>()) {
          expect(hiraToKata(c[0] as String), c[1]);
        }
      });
      test('furigana', () {
        for (final c in (k['furigana'] as List).cast<List>()) {
          expect(furiganaAnki(c[0] as String, c[1] as String), c[2], reason: '${c[0]}/${c[1]}');
        }
      });
      test('morae and pitch', () {
        for (final c in (k['morae'] as List).cast<List>()) {
          expect(morae(c[0] as String), c[1]);
        }
        for (final c in (k['pitch_html'] as List).cast<List>()) {
          expect(pitchHtml(c[0] as String, c[1] as int), c[2]);
        }
      });
    });

    group('subtitles', () {
      test('names', () {
        for (final c in (fx['names'] as List).cast<Map<String, dynamic>>()) {
          final n = c['name'] as String;
          expect(episodeNumber(n), c['episode'], reason: 'episode of $n');
          expect(cleanShowName(n), c['clean'], reason: 'show name of $n');
          expect(guessLanguage(baseName(n)), c['language'], reason: 'language of $n');
        }
      });
      test('clean_text', () {
        for (final c in (fx['clean_text'] as List).cast<List>()) {
          expect(cleanText(c[0] as String), c[1], reason: c[0]);
          expect(cleanText(c[0] as String, stripSpeakers: false), c[2], reason: c[0]);
        }
      });
      for (final c in (fx['subs'] as List).cast<Map<String, dynamic>>()) {
        test('parse ${c['file']}', () {
          final bytes = File('test/fixtures/subs/${c['file']}').readAsBytesSync();
          final t = loadSubtitleFile(bytes, c['file'] as String);
          expect(t.language, c['language']);
          expect([for (final l in t.lines) [l.index, l.start, l.end, l.text]], c['lines']);
        });
      }
      test('sync', () {
        for (final c in (fx['sync'] as List).cast<Map<String, dynamic>>()) {
          final track = SubTrack([for (final s in (c['track'] as List).cast<int>()) SubLine(0, s, s + 1200, '')]);
          final ref = SubTrack([for (final s in (c['ref'] as List).cast<int>()) SubLine(0, s, s + 1200, '')], delay: c['ref_delay'] as int);
          final (off, ratio) = estimateOffset(track, ref);
          expect(off, (c['result'] as List)[0]);
          expect(ratio, closeTo(((c['result'] as List)[1] as num).toDouble(), 1e-12));
        }
      });
      test('chapters', () {
        final ch = fx['chapters'] as Map<String, dynamic>;
        for (final k in (ch['kinds'] as List).cast<List>()) {
          expect(Chapter(0, 1, k[0] as String).kind, k[1], reason: k[0]);
        }
        for (final r in (ch['regions'] as List).cast<List>()) {
          final spans = [for (final s in (r[3] as List).cast<List>()) (s[0] as int, s[1] as int)];
          final got = songRegion(Chapter(r[0] as int, r[1] as int, r[2] as String), spans);
          expect(got == null ? null : [got.$1, got.$2], r[4]);
        }
      });
      test('subtitle matching', () {
        final m = fx['match'] as Map<String, dynamic>;
        final got = matchSubtitles(m['video'] as String, (m['paths'] as List).cast<String>(), guessLanguage);
        expect([for (final c in got) [c.path, c.language, c.score]], m['result']);
      });
    });
  }
}

/// Python's default string ordering (by code point). Dart's compareTo orders by UTF-16 code unit, which only differs
/// for characters outside the BMP.
int _pyCompare(String a, String b) => a.compareTo(b);

int _listCompare(List a, List b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    final x = a[i], y = b[i];
    final c = x is num && y is num ? x.compareTo(y) : '$x'.compareTo('$y');
    if (c != 0) return c;
  }
  return a.length.compareTo(b.length);
}
