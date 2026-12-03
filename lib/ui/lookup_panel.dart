// The dictionary popup: entries for the tapped text, with reading, pitch accent, frequency and senses.
import 'package:material_ui/material_ui.dart';

import '../core/dictionary/dictionary_db.dart';
import '../core/dictionary/kana.dart';
import '../core/dictionary/translator.dart';

class LookupPanel extends StatelessWidget {
  const LookupPanel({super.key, required this.results, required this.onClose, this.onAdd, this.isAdded});
  final List<LookupResult> results;
  final VoidCallback onClose;
  final void Function(LookupResult)? onAdd;
  final bool Function(LookupResult)? isAdded;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xF21E1F24),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Row(children: [
          const SizedBox(width: 16),
          Expanded(
            child: Text(results.isEmpty ? 'No dictionary entry' : '「${results.first.source}」',
                style: const TextStyle(color: Colors.white70)),
          ),
          IconButton(icon: const Icon(Icons.close), onPressed: onClose),
        ]),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            itemCount: results.length,
            separatorBuilder: (_, _) => const Divider(height: 24),
            itemBuilder: (context, i) =>
                _EntryView(result: results[i], onAdd: onAdd, added: isAdded?.call(results[i]) ?? false),
          ),
        ),
      ]),
    );
  }
}

class _EntryView extends StatelessWidget {
  const _EntryView({required this.result, this.onAdd, this.added = false});
  final LookupResult result;
  final bool added;
  final void Function(LookupResult)? onAdd;

  @override
  Widget build(BuildContext context) {
    final e = result.entry;
    final stars = frequencyStars(e);
    final rank = e.frequencyRank();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Flexible(child: Text(e.expression, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600))),
        const SizedBox(width: 10),
        if (e.reading.isNotEmpty && e.reading != e.expression)
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: e.pitches.isEmpty
                  ? Text(e.reading, style: const TextStyle(fontSize: 18, color: Colors.white70))
                  : PitchReading(reading: e.reading, position: e.pitches.first),
            ),
          ),
        const Spacer(),
        added
            ? const FilledButton.tonal(onPressed: null, child: Text('✓ Queued'))
            : FilledButton.tonal(
                onPressed: onAdd == null ? null : () => onAdd!(result),
                child: const Text('＋ Anki'),
              ),
      ]),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (stars > 0) Text('★' * stars, style: const TextStyle(color: Color(0xFFFFC857))),
        if (rank != null) Text('#$rank', style: const TextStyle(color: Colors.white54)),
        if (e.pitches.length > 1 || (e.pitches.isNotEmpty && (e.reading.isEmpty || e.reading == e.expression)))
          Text(e.pitches.map((p) => '[$p]').join(' '), style: const TextStyle(color: Color(0xFFFFB36B))),
        if (result.trace.isNotEmpty)
          Text('${result.source} ← ${result.trace.join(' ← ')}', style: const TextStyle(color: Colors.white54, fontSize: 12)),
      ]),
      const SizedBox(height: 8),
      for (var i = 0; i < e.senses.length; i++) _Sense(index: i + 1, tags: e.senses[i].$1, glosses: e.senses[i].$2),
    ]);
  }
}

class _Sense extends StatelessWidget {
  const _Sense({required this.index, required this.tags, required this.glosses});
  final int index;
  final String tags;
  final List<String> glosses;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text.rich(TextSpan(children: [
          TextSpan(text: '$index. ', style: const TextStyle(color: Colors.white54)),
          if (tags.isNotEmpty) TextSpan(text: '($tags) ', style: const TextStyle(color: Color(0xFF7EC8FF), fontSize: 13)),
          TextSpan(text: glosses.join('; ')),
        ])),
      );
}

/// Reading with an overline on high morae and ꜜ after the drop (same pattern as desktop's pitch_html).
class PitchReading extends StatelessWidget {
  const PitchReading({super.key, required this.reading, required this.position});
  final String reading;
  final int position;
  @override
  Widget build(BuildContext context) {
    final ms = morae(reading);
    final pat = pitchPattern(ms.length, position);
    const hi = TextStyle(color: Color(0xFFFFB36B), decoration: TextDecoration.overline, decorationColor: Color(0xFFFFB36B));
    return Text.rich(
      TextSpan(style: const TextStyle(fontSize: 18, color: Colors.white70), children: [
        for (var i = 0; i < ms.length; i++) ...[
          TextSpan(text: ms[i], style: pat[i] ? hi : null),
          if (pat[i] && !pat[i + 1]) const TextSpan(text: 'ꜜ', style: TextStyle(color: Color(0xFFFF8C69))),
        ],
        TextSpan(text: ' [$position]', style: const TextStyle(fontSize: 13, color: Colors.white38)),
      ]),
    );
  }
}

/// Convenience for callers that only have a TermEntry.
String headword(TermEntry e) => e.reading.isEmpty || e.reading == e.expression ? e.expression : '${e.expression}【${e.reading}】';
