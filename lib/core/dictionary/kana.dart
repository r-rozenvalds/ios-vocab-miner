// Kana helpers. Port of desktop app/dictionary/kana.py.
//
// Strings are handled as UTF-16 code units (Dart's String indexing). Every character these helpers care
// about is in the BMP, so offsets match Python's code-point offsets for Japanese text.

const int _kataStart = 0x30A1, _kataEnd = 0x30F6, _offset = 0x60;

String kataToHira(String text) {
  final b = StringBuffer();
  for (final c in text.codeUnits) {
    b.writeCharCode(c >= _kataStart && c <= _kataEnd ? c - _offset : c);
  }
  return b.toString();
}

String hiraToKata(String text) {
  final b = StringBuffer();
  for (final c in text.codeUnits) {
    b.writeCharCode(c >= _kataStart - _offset && c <= _kataEnd - _offset ? c + _offset : c);
  }
  return b.toString();
}

bool isKanaCode(int o) => (o >= 0x3041 && o <= 0x309F) || (o >= 0x30A0 && o <= 0x30FF); // includes ー (0x30FC)
bool isKanjiCode(int o) =>
    (o >= 0x4E00 && o <= 0x9FFF) || (o >= 0x3400 && o <= 0x4DBF) || o == 0x3005 /*々*/ || o == 0x3006 /*〆*/ || o == 0x30F6 /*ヶ*/;
bool isJapaneseCode(int o) => isKanaCode(o) || isKanjiCode(o) || o == 0x3007 /*〇*/ || o == 0x30F5 /*ヵ*/ || o == 0x30F6;

bool isKana(String c) => c.isNotEmpty && isKanaCode(c.codeUnitAt(0));
bool isKanji(String c) => c.isNotEmpty && isKanjiCode(c.codeUnitAt(0));
bool isJapanese(String c) => c.isNotEmpty && isJapaneseCode(c.codeUnitAt(0));

bool hasKanji(String text) => text.codeUnits.any(isKanjiCode);
bool allKana(String text) => text.codeUnits.every(isKanaCode);

/// Split [expression] into (text, reading-or-empty) segments by aligning kana.
/// 食べる/たべる -> [(食, た), (べる, "")]. Falls back to a single segment.
List<(String, String)> furiganaSegments(String expression, String reading) {
  if (reading.isEmpty || !hasKanji(expression) || expression == reading) return [(expression, '')];
  final groups = <(String, bool)>[];
  for (final c in expression.split('')) {
    final k = !isKana(c);
    if (groups.isNotEmpty && groups.last.$2 == k) {
      groups[groups.length - 1] = (groups.last.$1 + c, k);
    } else {
      groups.add((c, k));
    }
  }
  final hira = kataToHira(reading);

  List<(String, String)>? solve(int gi, int pos) {
    if (gi == groups.length) return pos == hira.length ? [] : null;
    final (text, isK) = groups[gi];
    if (!isK) {
      final t = kataToHira(text);
      if (hira.startsWith(t, pos)) {
        final rest = solve(gi + 1, pos + t.length);
        return rest == null ? null : [(text, ''), ...rest];
      }
      return null;
    }
    for (var end = pos + 1; end <= hira.length; end++) {
      final rest = solve(gi + 1, end);
      if (rest != null) return [(text, reading.substring(pos, end)), ...rest];
    }
    return null;
  }

  return solve(0, 0) ?? [(expression, reading)];
}

/// Anki-style furigana: 食[た]べる.
String furiganaAnki(String expression, String reading) {
  final out = StringBuffer();
  for (final (text, r) in furiganaSegments(expression, reading)) {
    out.write(r.isNotEmpty ? ' $text[$r]' : text);
  }
  return out.toString().trim();
}

const _small = 'ゃゅょぁぃぅぇぉゎャュョァィゥェォヮ';

/// Split kana into morae (きょう -> [きょ, う]).
List<String> morae(String reading) {
  final out = <String>[];
  for (final c in reading.split('')) {
    if (_small.contains(c) && out.isNotEmpty) {
      out[out.length - 1] += c;
    } else {
      out.add(c);
    }
  }
  return out;
}

/// High/low for each mora plus the following particle (length n+1). 0 = heiban.
List<bool> pitchPattern(int nMorae, int position) {
  if (position == 0) return [false, for (var i = 0; i < nMorae; i++) true];
  if (position == 1) return [true, for (var i = 0; i < nMorae; i++) false];
  return [false, for (var i = 1; i <= nMorae; i++) i < position];
}

/// Escape like Python's html.escape(s) (quote=True): & < > " '.
String htmlEscape(String s, {bool quote = true}) {
  var r = s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  if (quote) r = r.replaceAll('"', '&quot;').replaceAll("'", '&#x27;');
  return r;
}

/// Reading with an overline on high morae and ꜜ after the drop, e.g. や̄ꜜね [1].
String pitchHtml(String reading, int position) {
  final ms = morae(reading);
  final pat = pitchPattern(ms.length, position);
  final parts = StringBuffer();
  for (var i = 0; i < ms.length; i++) {
    var txt = htmlEscape(ms[i]);
    if (pat[i]) txt = "<span style='color:#ffb36b; text-decoration: overline'>$txt</span>";
    parts.write(txt);
    if (pat[i] && !pat[i + 1]) parts.write("<span style='color:#ff8c69'>ꜜ</span>");
  }
  return "$parts <span style='color:#8a8a8a'>[$position]</span>";
}
