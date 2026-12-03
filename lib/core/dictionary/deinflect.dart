// Rule-based deinflection, ported from Yomitan's LanguageTransformer (GPL-3.0) via desktop
// app/dictionary/deinflect.py. Rules: assets/dictionary/ja_transforms.json.
import 'dart:convert';

const int maxResults = 2048;

class _Rule {
  const _Rule(this.type, this.inflected, this.deinflected, this.conditionsIn, this.conditionsOut);
  final String type; // suffix | wholeWord
  final String inflected;
  final String deinflected;
  final int conditionsIn;
  final int conditionsOut;
}

class _Transform {
  const _Transform(this.id, this.name, this.rules);
  final String id;
  final String name;
  final List<_Rule> rules;
}

class Deinflection {
  const Deinflection(this.text, this.conditions, this.trace);
  final String text;
  final int conditions; // 0 = no constraint (the original text)
  final List<String> trace; // transform names, outermost first
}

class Deinflector {
  Deinflector.fromJson(String json) {
    final data = jsonDecode(json) as Map<String, dynamic>;
    final conds = (data['conditions'] as Map).cast<String, dynamic>();
    final names = conds.keys.toList();
    // Python ints are unbounded; there are ~22 conditions, so 64-bit ints are plenty.
    assert(names.length < 63);
    final bit = {for (var i = 0; i < names.length; i++) names[i]: 1 << i};
    int expand(String name) {
      var flags = bit[name]!;
      for (final sub in (conds[name]['subConditions'] as List).cast<String>()) {
        flags |= expand(sub);
      }
      return flags;
    }

    for (final n in names) {
      _flags[n] = expand(n);
    }
    for (final t in (data['transforms'] as List).cast<Map<String, dynamic>>()) {
      final rules = [
        for (final r in (t['rules'] as List).cast<Map<String, dynamic>>())
          _Rule(r['type'] as String, r['inflected'] as String, r['deinflected'] as String,
              flags((r['conditionsIn'] as List).cast<String>()), flags((r['conditionsOut'] as List).cast<String>())),
      ];
      final tr = _Transform(t['id'] as String, t['name'] as String, rules);
      _transforms.add(tr);
    }
    for (final t in _transforms) {
      for (final r in t.rules) {
        if (r.type == 'wholeWord') {
          _whole.putIfAbsent(r.inflected, () => []).add((t, r));
        } else if (r.inflected.isNotEmpty) {
          _byLast.putIfAbsent(r.inflected[r.inflected.length - 1], () => []).add((t, r));
        } else {
          _any.add((t, r));
        }
      }
    }
  }

  final Map<String, int> _flags = {};
  final List<_Transform> _transforms = [];
  final Map<String, List<(_Transform, _Rule)>> _byLast = {};
  final Map<String, List<(_Transform, _Rule)>> _whole = {};
  final List<(_Transform, _Rule)> _any = [];
  final _cache = _Lru<String, List<Deinflection>>(8192);

  int flags(Iterable<String> names) {
    var f = 0;
    for (final n in names) {
      f |= _flags[n] ?? 0;
    }
    return f;
  }

  /// Condition flags for a dictionary entry's space-separated rule identifiers (v1, v5, adj-i…).
  int posFlags(String rules) => rules.isEmpty ? 0 : flags(rules.split(RegExp(r'\s+')).where((s) => s.isNotEmpty));

  static bool matches(int current, int needed) => current == 0 || (current & needed) != 0;

  Iterable<(_Transform, _Rule)> _candidates(String text) sync* {
    if (text.isNotEmpty) yield* _byLast[text[text.length - 1]] ?? const [];
    yield* _whole[text] ?? const [];
    yield* _any;
  }

  List<Deinflection> deinflect(String text) => _cache.getOrPut(text, () => _deinflect(text));

  List<Deinflection> _deinflect(String text) {
    final results = <Deinflection>[Deinflection(text, 0, const [])];
    final seenTrace = <List<(String, String)>>[[]];
    var i = 0;
    while (i < results.length && results.length < maxResults) {
      final cur = results[i];
      final frames = seenTrace[i];
      for (final (t, r) in _candidates(cur.text)) {
        if (!matches(cur.conditions, r.conditionsIn)) continue;
        final String newText;
        if (r.type == 'suffix') {
          if (!cur.text.endsWith(r.inflected)) continue;
          newText = cur.text.substring(0, cur.text.length - r.inflected.length) + r.deinflected;
        } else {
          newText = r.deinflected;
        }
        // Avoid cycles: the same transform applied again to the same text.
        if (frames.any((f) => f.$1 == t.id && f.$2 == cur.text)) continue;
        results.add(Deinflection(newText, r.conditionsOut, [t.name, ...cur.trace]));
        seenTrace.add([(t.id, cur.text), ...frames]);
      }
      i++;
    }
    return List.unmodifiable(results);
  }
}

/// Tiny LRU cache (Python's functools.lru_cache equivalent).
class _Lru<K, V> {
  _Lru(this.capacity);
  final int capacity;
  final _map = <K, V>{}; // insertion-ordered (LinkedHashMap)

  V getOrPut(K key, V Function() compute) {
    final v = _map.remove(key);
    if (v != null) {
      _map[key] = v;
      return v;
    }
    final nv = compute();
    _map[key] = nv;
    if (_map.length > capacity) _map.remove(_map.keys.first);
    return nv;
  }

  void clear() => _map.clear();
}

class Lru<K, V> extends _Lru<K, V> {
  Lru(super.capacity);
}
