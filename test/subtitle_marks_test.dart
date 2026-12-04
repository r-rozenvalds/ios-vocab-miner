import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/ui/subtitle_view.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('marked span keeps the text and colours only the marked words', () {
    const text = '消耗戦だ\n怠るなよ';
    final span = markedSpan(text, const TextStyle(color: Color(0xFFFFFFFF)), [
      (0, 3, WordState.unknown),
      (5, 7, WordState.mined),
      (6, 9, WordState.learning), // overlaps the previous mark: skipped
    ]);
    expect(span.toPlainText(), text);
    final kids = span.children!.cast<TextSpan>();
    expect(kids.map((k) => k.text), ['消耗戦', 'だ\n', '怠る', 'なよ']);
    expect(kids[0].style!.color, unknownColor);
    expect(kids[2].style!.color, minedColor);
    expect(kids[1].style, isNull);
  });

  test('no marks: a single plain span', () {
    final span = markedSpan('abc', const TextStyle(), const []);
    expect(span.text, 'abc');
    expect(span.children, isNull);
  });
}
