// The subtitle line, painted by the app (outlined text, like anime subs) so that a tap maps to a character.
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// How a word of the line is drawn: unknown and mined words in colour, Anki new/learning words underlined (desktop
/// colours), mature words plain.
enum WordState { unknown, newCard, learning, mined }

typedef WordMark = (int start, int end, WordState state);

const unknownColor = Color(0xFFFFB86B);
const minedColor = Color(0xFFC08CFF);

TextStyle? _markStyle(WordState s) => switch (s) {
      WordState.unknown => const TextStyle(color: unknownColor),
      WordState.mined => const TextStyle(color: minedColor),
      WordState.newCard => const TextStyle(
          decoration: TextDecoration.underline, decorationColor: Color(0xFF4EA8F2), decorationThickness: 2.5),
      WordState.learning => const TextStyle(
          decoration: TextDecoration.underline, decorationColor: Color(0xFFF2C14E), decorationThickness: 2.5),
    };

/// The line as spans, one per marked word, on top of [base].
TextSpan markedSpan(String text, TextStyle base, List<WordMark> marks) {
  if (marks.isEmpty) return TextSpan(text: text, style: base);
  final children = <TextSpan>[];
  var i = 0;
  for (final (start, end, state) in marks) {
    if (start < i || end > text.length || start >= end) continue;
    if (start > i) children.add(TextSpan(text: text.substring(i, start)));
    children.add(TextSpan(text: text.substring(start, end), style: _markStyle(state)));
    i = end;
  }
  if (i < text.length) children.add(TextSpan(text: text.substring(i)));
  return TextSpan(style: base, children: children);
}

class SubtitleView extends StatelessWidget {
  const SubtitleView({
    super.key,
    required this.text,
    this.fontSize = 26,
    this.highlight,
    this.onTapChar,
    this.onSwipe,
    this.marks = const [],
  });

  final String text;
  final double fontSize;
  final TextRange? highlight; // matched word, drawn with a background
  final void Function(int index)? onTapChar; // index into text (UTF-16)
  final void Function(int direction)? onSwipe; // -1 = previous line, +1 = next line
  final List<WordMark> marks; // sorted by start, not overlapping

  TextStyle get _style => TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600, height: 1.35);

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, constraints) {
      final painter = layoutSubtitle(text, _style, constraints.maxWidth);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final i = charIndexAt(painter, text, d.localPosition);
          if (i != null) onTapChar?.call(i);
        },
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v.abs() > 200) onSwipe?.call(v < 0 ? 1 : -1); // swipe left = next line
        },
        child: CustomPaint(size: painter.size, painter: _SubtitlePainter(text, _style, painter, highlight, marks)),
      );
    });
  }
}

TextPainter layoutSubtitle(String text, TextStyle style, double maxWidth) => TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth.isFinite ? maxWidth : 10000);

/// The character under [pos], or null. Each character's box is checked (lines are short), with a little slack so
/// a slightly-off tap on a small character still counts.
int? charIndexAt(TextPainter painter, String text, Offset pos) {
  int? best;
  var bestDist = double.infinity;
  for (var i = 0; i < text.length; i++) {
    if (text[i] == '\n') continue;
    for (final b in painter.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1))) {
      final r = b.toRect();
      if (r.inflate(2).contains(pos)) return i;
      // Nearest character on the same row, within half a character's width.
      if (pos.dy >= r.top && pos.dy <= r.bottom) {
        final d = (pos.dx - r.center.dx).abs();
        if (d < bestDist && d < r.width) {
          bestDist = d;
          best = i;
        }
      }
    }
  }
  return best;
}

class _SubtitlePainter extends CustomPainter {
  _SubtitlePainter(this.text, this.style, this.fill, this.highlight, this.marks);
  final String text;
  final List<WordMark> marks;
  final TextStyle style;
  final TextPainter fill;
  final TextRange? highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final h = highlight;
    if (h != null && h.isValid && h.end <= text.length) {
      final paint = Paint()..color = const Color(0xCC466EBE);
      for (final b in fill.getBoxesForSelection(TextSelection(baseOffset: h.start, extentOffset: h.end))) {
        canvas.drawRRect(RRect.fromRectAndRadius(b.toRect().inflate(1), const Radius.circular(4)), paint);
      }
    }
    final stroke = TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = style.fontSize! * 0.16
            ..strokeJoin = StrokeJoin.round
            ..color = const Color(0xFF000000),
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: fill.width);
    // Same layout width -> same line breaks; center both in the painted area.
    stroke.paint(canvas, Offset((size.width - stroke.width) / 2, 0));
    final white = TextPainter(
      text: markedSpan(text, style.copyWith(color: const Color(0xFFFFFFFF)), marks),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: fill.width);
    white.paint(canvas, Offset((size.width - white.width) / 2, 0));
  }

  @override
  bool shouldRepaint(_SubtitlePainter old) => old.text != text || old.highlight != highlight || old.style != style || !listEquals(old.marks, marks);
}
