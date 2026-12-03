import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// In-app log: shown on the Log tab and appended to Documents/spike.log (visible in the Files app).
class SpikeLog extends ChangeNotifier {
  SpikeLog._();
  static final SpikeLog instance = SpikeLog._();

  final List<String> lines = [];
  IOSink? _sink;

  Future<void> init() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      _sink = File('${dir.path}${Platform.pathSeparator}spike.log').openWrite(mode: FileMode.append);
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
    _sink?.writeln(line);
    debugPrint(line);
    notifyListeners();
  }

  /// TorBox permalinks carry the API key as `token=`; never write it to the log.
  static String redact(String s) => s.replaceAll(RegExp(r'token=[^&\s]+'), 'token=***');

  static String _two(int v) => v.toString().padLeft(2, '0');
}

void log(String msg) => SpikeLog.instance.add(msg);
