// The mined-card queue: what's waiting for AnkiMobile, a button to send it, and the Anki settings.
import 'package:material_ui/material_ui.dart';

import '../anki/card_queue.dart';
import '../app/services.dart';

/// App-bar button with the number of cards waiting; opens the queue.
class AnkiQueueButton extends StatelessWidget {
  const AnkiQueueButton({super.key, this.beforeSend, this.onMessage});
  final VoidCallback? beforeSend; // e.g. pause the player before switching to AnkiMobile
  final void Function(String message)? onMessage; // instead of a snackbar (the player shows it at the top)

  @override
  Widget build(BuildContext context) {
    final q = AppServices.instance.cards;
    return ListenableBuilder(
      listenable: q,
      builder: (context, _) {
        final n = q.unsent.length;
        return IconButton(
          tooltip: 'Anki cards',
          icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: const Icon(Icons.style)),
          onPressed: () => showAnkiQueue(context, beforeSend: beforeSend, onMessage: onMessage),
        );
      },
    );
  }
}

Future<void> showAnkiQueue(BuildContext context, {VoidCallback? beforeSend, void Function(String)? onMessage}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => FractionallySizedBox(heightFactor: 0.85, child: _QueueSheet(beforeSend: beforeSend, onMessage: onMessage)),
    );

class _QueueSheet extends StatelessWidget {
  const _QueueSheet({this.beforeSend, this.onMessage});
  final VoidCallback? beforeSend;
  final void Function(String)? onMessage;

  @override
  Widget build(BuildContext context) {
    final q = AppServices.instance.cards;
    final s = AppServices.instance.settings;
    return SafeArea(
      child: ListenableBuilder(
        listenable: q,
        builder: (context, _) {
          final unsent = q.unsent.toList().reversed.toList();
          final sent = q.cards.where((c) => c.status == CardStatus.sent).toList().reversed.take(20).toList();
          final ready = q.readyCount;
          return Column(children: [
            ListTile(
              title: Text('Anki cards · ${unsent.length} waiting'),
              subtitle: Text('Deck "${s.ankiDeck}" · note type "${s.ankiNoteType}"'),
              trailing: IconButton(icon: const Icon(Icons.settings), onPressed: () => editAnkiSettings(context)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: q.sending
                      ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send),
                  label: Text(q.sending ? 'Sending…' : 'Send $ready to AnkiMobile'),
                  onPressed: q.sending || ready == 0
                      ? null
                      : () async {
                          beforeSend?.call();
                          final msg = await q.sendAll();
                          if (onMessage != null) {
                            onMessage!(msg);
                          } else if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                          }
                        },
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            Expanded(
              child: ListView(children: [
                if (unsent.isEmpty)
                  const ListTile(title: Text('No cards waiting. Tap a word, then ＋ Anki.')),
                for (final c in unsent) _CardTile(card: c),
                if (sent.isNotEmpty) const ListTile(dense: true, title: Text('Recently sent')),
                for (final c in sent) _CardTile(card: c),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({required this.card});
  final QueuedCard card;

  @override
  Widget build(BuildContext context) {
    final c = card;
    final (icon, label) = switch (c.status) {
      CardStatus.preparing => (Icons.hourglass_top, 'Preparing ${c.pending.join(', ')}…'),
      CardStatus.ready => (Icons.check_circle_outline, 'Ready'),
      CardStatus.sending => (Icons.send, 'Sending…'),
      CardStatus.sent => (Icons.done_all, 'Sent'),
      CardStatus.failed => (Icons.error_outline, 'Not sent'),
    };
    final media = [
      if (c.media.containsKey('screenshot')) 'image',
      if (c.media.containsKey('sentence-audio')) 'sentence audio',
      if (c.media.containsKey('word-audio')) 'word audio',
    ];
    return ListTile(
      leading: Icon(icon),
      title: Text(c.word),
      subtitle: Text(
        [c.sentence.replaceAll('\n', ' '), label, if (media.isNotEmpty) media.join(' · '), if (c.error.isNotEmpty) c.error]
            .join('\n'),
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
      isThreeLine: true,
      trailing: c.status == CardStatus.sent || c.status == CardStatus.sending
          ? null
          : IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => AppServices.instance.cards.remove(c),
            ),
    );
  }
}

Future<void> editAnkiSettings(BuildContext context) async {
  final s = AppServices.instance.settings;
  final deck = TextEditingController(text: s.ankiDeck);
  final type = TextEditingController(text: s.ankiNoteType);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Anki'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: deck, decoration: const InputDecoration(labelText: 'Deck (exact name in AnkiMobile)')),
        TextField(controller: type, decoration: const InputDecoration(labelText: 'Note type')),
        const SizedBox(height: 8),
        const Text('Fields filled: Front target word, Front sentence, Back translation, Back explanation, Back-Image, '
            'Back-audio, Back-audio-example.', style: TextStyle(fontSize: 12, color: Colors.white54)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true) {
    if (deck.text.trim().isNotEmpty) s.ankiDeck = deck.text.trim();
    if (type.text.trim().isNotEmpty) s.ankiNoteType = type.text.trim();
  }
}
