// Downloads and network rules: the check before streaming, the per-episode download button, the Downloads screen.
import 'package:material_ui/material_ui.dart';

import '../app/downloads.dart';
import '../app/library.dart';
import '../app/services.dart';
import '../subs/jimaku.dart';
import '../torbox/client.dart';

/// Starts downloading [e] (with its subtitles) and returns a message for the user.
Future<String> startDownload(Episode e) async {
  final s = AppServices.instance;
  final client = s.torbox;
  if (client == null) return 'Add your TorBox API key first';
  final entry = s.settings.jimakuEntryFor(e.torrent.id);
  final key = s.settings.jimakuKey;
  return s.downloads.download(e, client, jimaku: key.isEmpty ? null : JimakuClient(key), jimakuEntry: entry);
}

/// Whether [e] may be played now: downloaded, or streamable under the mobile-data rule (asks when set to "ask").
Future<bool> confirmStream(BuildContext context, Episode e) async {
  final s = AppServices.instance;
  if (s.downloads.localPath(e) != null) return true;
  final net = await currentNetwork();
  if (net == Net.wifi || !context.mounted) return true;
  if (net == Net.offline) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('No connection'),
        content: const Text('This episode isn\'t downloaded. Download episodes on Wi-Fi to watch them offline.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    return false;
  }
  final rule = s.settings.streamOnCellular;
  if (rule == 'allow') return true;
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(rule == 'never' ? 'Streaming on mobile data is off' : 'Stream on mobile data?'),
      content: Text('${e.file.name}\n\nThe whole file is ${fmtSize(e.file.size)}; streaming uses about that much '
          'data for the full episode.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'download'), child: const Text('Download on Wi-Fi')),
        if (rule != 'never') FilledButton(onPressed: () => Navigator.pop(ctx, 'stream'), child: const Text('Stream')),
      ],
    ),
  );
  if (choice == 'download') {
    final msg = await startDownload(e);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
  return choice == 'stream';
}

String _progressText(DownloadState d) {
  if (d.done) return 'Downloaded · ${fmtSize(d.size)}';
  if (d.failed) return 'Download failed · tap to retry';
  if (d.waitingForWifi) return 'Waiting for Wi-Fi · ${fmtSize(d.size)}';
  final pct = (d.progress * 100).clamp(0, 100).toStringAsFixed(0);
  final speed = d.speed > 0 ? ' · ${d.speed.toStringAsFixed(1)} MB/s' : '';
  final left = d.remaining.inSeconds > 0 ? ' · ${_dur(d.remaining)} left' : '';
  return d.status.name == 'paused' ? 'Paused · $pct%' : 'Downloading $pct% of ${fmtSize(d.size)}$speed$left';
}

String _dur(Duration d) => d.inHours > 0 ? '${d.inHours} h ${d.inMinutes % 60} min' : '${d.inMinutes.clamp(1, 59)} min';

/// The episode row's download control: download / progress (tap to cancel) / downloaded (tap to delete).
class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.episode});
  final Episode episode;

  @override
  Widget build(BuildContext context) {
    final dl = AppServices.instance.downloads;
    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final d = dl.stateOf(episode);
        void toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
        if (d == null || d.failed) {
          return IconButton(
            tooltip: d == null ? 'Download (${fmtSize(episode.file.size)})' : 'Retry download',
            icon: Icon(d == null ? Icons.download_outlined : Icons.error_outline),
            onPressed: () async {
              if (d != null) await dl.cancel(episode);
              final msg = await startDownload(episode);
              if (context.mounted) toast(msg);
            },
          );
        }
        if (d.done) {
          return IconButton(
            tooltip: 'Downloaded',
            icon: const Icon(Icons.download_done, color: Colors.green),
            onPressed: () async {
              if (await _confirmDelete(context, d.name) && context.mounted) await dl.cancel(episode);
            },
          );
        }
        return IconButton(
          tooltip: 'Cancel download',
          onPressed: () async {
            if (await _confirmDelete(context, d.name, cancel: true)) await dl.cancel(episode);
          },
          icon: SizedBox.square(
            dimension: 24,
            child: d.waitingForWifi
                ? const Icon(Icons.wifi_off)
                : CircularProgressIndicator(value: d.progress > 0 ? d.progress : null, strokeWidth: 3),
          ),
        );
      },
    );
  }
}

/// The download's state line under the episode, or nothing.
class DownloadStatusLine extends StatelessWidget {
  const DownloadStatusLine({super.key, required this.episode});
  final Episode episode;
  @override
  Widget build(BuildContext context) {
    final dl = AppServices.instance.downloads;
    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final d = dl.stateOf(episode);
        if (d == null) return const SizedBox.shrink();
        return Text(_progressText(d), style: TextStyle(color: d.failed ? Colors.red : Colors.green.shade700));
      },
    );
  }
}

Future<bool> _confirmDelete(BuildContext context, String name, {bool cancel = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(cancel ? 'Cancel the download?' : 'Delete the download?'),
        content: Text(name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(cancel ? 'Cancel download' : 'Delete')),
        ],
      ),
    ) ??
    false;

/// Every download, the storage they use, and the network rules.
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  @override
  Widget build(BuildContext context) {
    final s = AppServices.instance;
    final dl = s.downloads;
    return Scaffold(
      appBar: AppBar(title: const Text('Downloads')),
      body: ListenableBuilder(
        listenable: dl,
        builder: (context, _) {
          final items = dl.items.values.toList()..sort((a, b) => a.name.compareTo(b.name));
          return ListView(children: [
            ListTile(
              title: const Text('Stream on mobile data'),
              subtitle: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'ask', label: Text('Ask')),
                  ButtonSegment(value: 'allow', label: Text('Allow')),
                  ButtonSegment(value: 'never', label: Text('Never')),
                ],
                selected: {s.settings.streamOnCellular},
                onSelectionChanged: (v) => setState(() => s.settings.streamOnCellular = v.first),
              ),
            ),
            SwitchListTile(
              title: const Text('Download on mobile data'),
              subtitle: const Text('Off: downloads wait for Wi-Fi (applies to new downloads)'),
              value: s.settings.downloadOnCellular,
              onChanged: (v) => setState(() => s.settings.downloadOnCellular = v),
            ),
            SwitchListTile(
              title: const Text('Delete watched downloads'),
              subtitle: const Text('When an episode is closed in its last 2 minutes'),
              value: s.settings.deleteWatched,
              onChanged: (v) => setState(() => s.settings.deleteWatched = v),
            ),
            const Divider(),
            ListTile(
              title: Text('${items.where((d) => d.done).length} downloaded · ${fmtSize(dl.usedBytes)}'),
              subtitle: const Text('Download from a show\'s episode list (the ⤓ button).'),
            ),
            for (final d in items)
              ListTile(
                leading: Icon(d.done ? Icons.download_done : (d.failed ? Icons.error_outline : Icons.downloading)),
                title: Text(d.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(_progressText(d)),
                trailing: IconButton(
                  tooltip: d.done ? 'Delete' : 'Cancel',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (await _confirmDelete(context, d.name, cancel: !d.done)) await dl.remove(d.taskId);
                  },
                ),
              ),
          ]);
        },
      ),
    );
  }
}
