// Python `re` compatibility for the patterns ported from the desktop app.
//
// Python 3 str patterns are Unicode-aware: \d matches any decimal digit (incl. fullwidth \uFF10-\uFF19), \w and \b treat
// letters of every script (so 話 is a word character). Dart/JS regexes are ASCII for these, so a Japanese file
// name like "第01話" or "話01" would match differently. This rewrites \d, \w, \W and \b into Unicode equivalents.

const _digit = r'0-9\uFF10-\uFF19';
const _word = r'\p{L}\p{N}\p{M}_';

RegExp pyRe(String pattern, {bool caseSensitive = true}) {
  final b = StringBuffer();
  var inClass = false;
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      final n = pattern[i + 1];
      i++;
      switch (n) {
        case 'd':
          b.write(inClass ? _digit : '[$_digit]');
        case 'w':
          b.write(inClass ? _word : '[$_word]');
        case 'W':
          b.write(inClass ? r'\P{L}' : '[^$_word]'); // only used outside classes here
        case 'b':
          b.write(inClass ? r'\b' : '(?:(?<=[$_word])(?![$_word])|(?<![$_word])(?=[$_word]))');
        default:
          b.write('\\$n');
      }
      continue;
    }
    if (c == '[' && !inClass) {
      inClass = true;
    } else if (c == ']' && inClass) {
      inClass = false;
    }
    b.write(c);
  }
  return RegExp(b.toString(), unicode: true, caseSensitive: caseSensitive);
}

/// int() of a digit string that may contain fullwidth digits.
int pyInt(String s) {
  final b = StringBuffer();
  for (final c in s.codeUnits) {
    b.writeCharCode(c >= 0xFF10 && c <= 0xFF19 ? c - 0xFF10 + 0x30 : c);
  }
  return int.parse(b.toString());
}

/// Python str.strip(chars).
String pyStrip(String s, String chars) {
  var a = 0, z = s.length;
  while (a < z && chars.contains(s[a])) {
    a++;
  }
  while (z > a && chars.contains(s[z - 1])) {
    z--;
  }
  return s.substring(a, z);
}
