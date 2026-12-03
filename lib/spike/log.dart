import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// In-app log: shown on the Log tab and appended to Documents/spike.log (visible in the Files app).
class SpikeLog extends ChangeNotifier {
  SpikeLog._();
  static final SpikeLog instance = SpikeLog._();

  final List<String> lines = [];
  File? _file;

  Future<void> init() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}spike.log');
      // Show the end of the previous session first: after a crash, that's where the last lines are.
      if (f.existsSync()) {
        final old = f.readAsLinesSync();
        if (old.length > 5000) f.writeAsStringSync(old.sublist(old.length - 1000).map((l) => '$l$_nl').join());
        lines.addAll(old.length > 150 ? old.sublist(old.length - 150) : old);
      }
      _file = f;
      add('--- start ${DateTime.now().toIso8601String()} (${Platform.operatingSystem} '
          '${Platform.operatingSystemVersion})');
    } catch (e) {
      add('log file unavailable: $e');
    }
  }

  void add(String msg) {
    final t = DateTime.now();
    final ts = '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}.${t.millisecond.toString().padLeft(3, '0')}';
    final line = '$ts  ${redact(msg)}';
    lines.add(line);
    if (lines.length > 2000) lines.removeRange(0, 500);
    // Synchronous append (no buffering), so the last lines survive a native crash. Fine at spike log volumes.
    try {
      _file?.writeAsStringSync('$line$_nl', mode: FileMode.append, flush: true);
    } catch (_) {}
    debugPrint(line);
    notifyListeners();
  }

  /// TorBox permalinks carry the API key as `token=`; never write it to the log.
  static String redact(String s) => s.replaceAll(RegExp(r'token=[^&\s]+'), 'token=***');

  static const _nl = '\n';

  static String _two(int v) => v.toString().padLeft(2, '0');
}

void log(String msg) => SpikeLog.instance.add(msg);
