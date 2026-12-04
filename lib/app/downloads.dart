// Episodes downloaded to the phone (iOS background URLSession through background_downloader: downloads continue
// while the app is closed). A downloaded episode plays, looks up and clips from the local file, with no network.
// Its subtitles are fetched at the same time, so it works fully offline.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../spike/log.dart';
import '../subs/jimaku.dart';
import '../torbox/client.dart';
import 'background.dart';
import 'library.dart';
import 'settings.dart';

const _group = 'episodes';

enum Net { offline, cellular, wifi }

Future<Net> currentNetwork() async {
  try {
    final r = await Connectivity().checkConnectivity();
    if (r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet)) return Net.wifi;
    if (r.contains(ConnectivityResult.mobile)) return Net.cellular;
    if (r.contains(ConnectivityResult.vpn) || r.contains(ConnectivityResult.other)) return Net.wifi;
    return Net.offline;
  } catch (_) {
    return Net.wifi; // unknown: don't block anything
  }
}

class DownloadState {
  DownloadState(this.taskId, this.name, this.size, this.status, this.progress);
  final String taskId;
  final String name; // video file name
  final int size; // bytes, from TorBox
  TaskStatus status;
  double progress; // 0..1
  double speed = -1; // MB/s
  Duration remaining = const Duration(seconds: -1);
  bool waitingForWifi = false;

  bool get done => status == TaskStatus.complete;
  bool get active => status == TaskStatus.enqueued || status == TaskStatus.running || status == TaskStatus.paused ||
      status == TaskStatus.waitingToRetry;
  bool get failed => status == TaskStatus.failed || status == TaskStatus.notFound;
}

String downloadId(int torrentId, int fileId) => 'ep_${torrentId}_$fileId';

class DownloadService extends ChangeNotifier {
  DownloadService(this._support, this._settings);
  final Directory _support;
  final AppSettings _settings;
  final Map<String, DownloadState> items = {};
  final _dl = FileDownloader();

  Directory get dir => Directory('${_support.path}/downloads');

  String _fileName(int torrentId, TorboxFile f) {
    final dot = f.name.lastIndexOf('.');
    return '${torrentId}_${f.id}${dot < 0 ? '.mkv' : f.name.substring(dot)}';
  }

  Future<void> start() async {
    await dir.create(recursive: true);
    // Videos can be re-downloaded: keep them out of the iCloud/iTunes backup.
    await BackgroundTask.excludeFromBackup(dir.path);
    _dl.updates.listen(_onUpdate);
    await _dl.start();
    for (final r in await _dl.database.allRecords(group: _group)) {
      final meta = _meta(r.task);
      items[r.taskId] = DownloadState(r.taskId, meta['name'] as String? ?? r.task.filename,
          (meta['size'] as num?)?.toInt() ?? 0, r.status, r.progress.clamp(0.0, 1.0));
    }
    // A record says complete but the file is gone (deleted, or iOS cleared it): forget it.
    for (final s in items.values.where((s) => s.done).toList()) {
      final rec = await _dl.database.recordForId(s.taskId);
      if (rec != null && !await File(await rec.task.filePath()).exists()) {
        items.remove(s.taskId);
        await _dl.database.deleteRecordWithId(s.taskId);
      }
    }
    log('downloads: ${items.values.where((s) => s.done).length} downloaded, '
        '${items.values.where((s) => s.active).length} in progress');
    notifyListeners();
  }

  Map<String, dynamic> _meta(Task t) {
    try {
      return (jsonDecode(t.metaData) as Map).cast<String, dynamic>();
    } catch (_) {
      return const {};
    }
  }

  void _onUpdate(TaskUpdate u) {
    final s = items[u.task.taskId];
    if (s == null) return;
    switch (u) {
      case TaskStatusUpdate():
        s.status = u.status;
        if (u.status == TaskStatus.complete) s.progress = 1;
        if (u.status != TaskStatus.enqueued) s.waitingForWifi = false;
        log('download ${s.name}: ${u.status.name}${u.exception != null ? ' (${u.exception!.description})' : ''}');
      case TaskProgressUpdate():
        if (u.progress >= 0) s.progress = u.progress;
        s.speed = u.networkSpeed;
        s.remaining = u.timeRemaining;
        if (u.progress >= 0 && s.status == TaskStatus.enqueued) s.status = TaskStatus.running;
    }
    notifyListeners();
  }

  DownloadState? stateOf(Episode e) => items[downloadId(e.torrent.id, e.file.id)];

  /// The local file of a finished download, else null.
  String? localPath(Episode e) {
    final s = stateOf(e);
    if (s == null || !s.done) return null;
    final p = '${dir.path}/${_fileName(e.torrent.id, e.file)}';
    return File(p).existsSync() ? p : null;
  }

  /// Starts (or retries) a download. Over mobile data it waits for Wi-Fi unless the setting allows it.
  Future<String> download(Episode e, TorboxClient client, {JimakuClient? jimaku, int? jimakuEntry}) async {
    final id = downloadId(e.torrent.id, e.file.id);
    final old = items[id];
    if (old != null && (old.active || old.done)) return old.done ? 'Already downloaded' : 'Already downloading';
    final wifiOnly = !_settings.downloadOnCellular;
    final task = DownloadTask(
      taskId: id,
      url: client.permalink(e.torrent.id, e.file.id), // redirects to a fresh CDN link
      filename: _fileName(e.torrent.id, e.file),
      directory: 'downloads',
      baseDirectory: BaseDirectory.applicationSupport,
      group: _group,
      updates: Updates.statusAndProgress,
      requiresWiFi: wifiOnly,
      retries: 3,
      allowPause: true,
      displayName: e.file.name,
      metaData: jsonEncode({'name': e.file.name, 'size': e.file.size, 'torrent': e.torrent.id, 'file': e.file.id}),
    );
    final st = DownloadState(id, e.file.name, e.file.size, TaskStatus.enqueued, 0);
    items[id] = st;
    notifyListeners();
    final ok = await _dl.enqueue(task);
    if (!ok) {
      st.status = TaskStatus.failed;
      notifyListeners();
      return 'Could not start the download';
    }
    log('download ${e.file.name}: queued (${fmtSize(e.file.size)}${wifiOnly ? ', Wi-Fi only' : ''})');
    unawaited(_prefetchSubtitles(e, client, jimaku, jimakuEntry));
    if (wifiOnly && await currentNetwork() != Net.wifi) {
      st.waitingForWifi = true;
      notifyListeners();
      return 'Will download on Wi-Fi (${fmtSize(e.file.size)})';
    }
    return 'Downloading ${fmtSize(e.file.size)}';
  }

  /// The torrent's subtitle files for this episode (kept by TorboxClient), or the best Jimaku file, remembered as
  /// the episode's subtitle choice so the player finds it offline.
  Future<void> _prefetchSubtitles(Episode e, TorboxClient client, JimakuClient? jimaku, int? entry) async {
    try {
      for (final f in [...e.japaneseCandidates, ...e.englishCandidates]) {
        await client.download(e.torrent.id, f.id);
      }
      if (e.japaneseCandidates.isNotEmpty || jimaku == null || entry == null) return;
      final key = episodeKey(e.torrent.id, e.file.id);
      final saved = _settings.episode(key);
      if (saved['sub'] != null) {
        // Already chosen: make sure the chosen Jimaku file is on disk.
        if (saved['jimaku_url'] is String) {
          await jimaku.download(JimakuFile(saved['jimaku_url'] as String, saved['jimaku_name'] as String? ?? '', 0));
        }
        return;
      }
      final files = await jimaku.files(entry, episode: e.number);
      final ranked = rankForEpisode(files.where((f) => f.isSubtitle || f.isArchive).toList(), (f) => f.name, e.number,
          videoName: e.file.name);
      if (ranked.isEmpty) return;
      final f = ranked.first;
      final bytes = await jimaku.download(f);
      var name = f.name;
      if (f.isArchive) {
        final inner = rankForEpisode(subtitlesInZip(bytes), (x) => x.$1, e.number, videoName: e.file.name);
        if (inner.isEmpty) return;
        name = inner.first.$1;
      }
      _settings.setEpisode(key, {...saved, 'sub': 'jimaku:$entry:$name', 'jimaku_url': f.url, 'jimaku_name': f.name});
      log('download ${e.file.name}: subtitles from Jimaku ($name)');
    } catch (err) {
      log('download ${e.file.name}: subtitles not fetched: $err');
    }
  }

  Future<void> cancel(Episode e) => remove(downloadId(e.torrent.id, e.file.id));

  /// Cancels a running download or deletes a finished one.
  Future<void> remove(String id) async {
    final rec = await _dl.database.recordForId(id);
    await _dl.cancelTaskWithId(id);
    if (rec != null) {
      try {
        final f = File(await rec.task.filePath());
        if (await f.exists()) await f.delete();
      } catch (e) {
        log('downloads: delete failed: $e');
      }
    }
    await _dl.database.deleteRecordWithId(id);
    final s = items.remove(id);
    if (s != null) log('download ${s.name}: removed');
    notifyListeners();
  }

  /// Bytes used by finished downloads.
  int get usedBytes => items.values.where((s) => s.done).fold(0, (a, s) => a + s.size);
}
