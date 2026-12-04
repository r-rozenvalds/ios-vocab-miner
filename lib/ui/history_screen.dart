// Mining history: every card mined on the phone, newest first, with search. Tapping one opens its episode at the
// moment it was mined.
import 'package:material_ui/material_ui.dart';

import '../anki/card_queue.dart';
import '../app/services.dart';
import 'home_view.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String _query = '';

  String _time(int ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> _open(QueuedCard c) async {
    final s = AppServices.instance;
    final show = s.shows.value?.where((x) => x.torrent.id == c.torrentId).firstOrNull;
    final index = show?.episodes.indexWhere((e) => e.file.id == c.fileId) ?? -1;
    if (show == null || index < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That episode isn\'t in your TorBox library any more')));
      return;
    }
    await openEpisode(context, show, index, startMs: c.timestampMs);
  }

  @override
  Widget build(BuildContext context) {
    final q = AppServices.instance.cards;
    return Scaffold(
      appBar: AppBar(title: const Text('Mining history')),
      body: ListenableBuilder(
        listenable: q,
        builder: (context, _) {
          final needle = _query.trim();
          final cards = q.cards.reversed
              .where((c) => needle.isEmpty || c.word.contains(needle) || c.sentence.contains(needle) || c.show.contains(needle))
              .toList();
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Word, sentence or show'),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: cards.isEmpty
                  ? const Center(child: Text('No mined cards yet'))
                  : ListView.separated(
                      itemCount: cards.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final c = cards[i];
                        final where = [
                          if (c.show.isNotEmpty) c.show,
                          if (c.episodeTitle.isNotEmpty) c.episodeTitle,
                          if (c.timestampMs != null) _time(c.timestampMs!),
                        ].join(' · ');
                        final canOpen = c.torrentId != null && c.fileId != null;
                        return ListTile(
                          title: Text(c.word, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(c.sentence.replaceAll('\n', ' '), maxLines: 2, overflow: TextOverflow.ellipsis),
                            Text('${where.isEmpty ? '' : '$where · '}${_date(c.created)}'
                                '${c.status == CardStatus.sent ? '' : ' · ${c.status.name}'}',
                                style: Theme.of(context).textTheme.bodySmall),
                          ]),
                          trailing: canOpen ? const Icon(Icons.play_arrow) : null,
                          onTap: canOpen ? () => _open(c) : null,
                        );
                      },
                    ),
            ),
          ]);
        },
      ),
    );
  }
}
