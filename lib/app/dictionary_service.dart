// Ships the dictionary inside the app as assets/dictionary/dictionary.db.gz (built in CI by
// tools/build_dictionary.py) and unpacks it into the support directory on first launch or after an update.
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../core/dictionary/deinflect.dart';
import '../core/dictionary/dictionary_db.dart';
import '../core/dictionary/translator.dart';

const _gzAsset = 'assets/dictionary/dictionary.db.gz';
const _versionAsset = 'assets/dictionary/dictionary.version';
const _rulesAsset = 'assets/dictionary/ja_transforms.json';

class DictionaryService {
  DictionaryService._(this.db, this.translator, this.version, this.rulesJson);
  final DictionaryDB db;
  final String rulesJson; // deinflection rules, to build a translator on another isolate
  final Translator translator;
  final String version;

  /// Opens the bundled dictionary, unpacking it first if needed. Returns null if the app was built without one.
  static Future<DictionaryService?> open({void Function(String)? status}) async {
    final rules = await rootBundle.loadString(_rulesAsset);
    String version;
    try {
      version = (await rootBundle.loadString(_versionAsset)).trim();
    } catch (_) {
      return null; // built without a dictionary (local development)
    }
    final dir = await getApplicationSupportDirectory();
    final dbFile = File('${dir.path}${Platform.pathSeparator}dictionary.db');
    final verFile = File('${dir.path}${Platform.pathSeparator}dictionary.version');
    final installed = await verFile.exists() ? (await verFile.readAsString()).trim() : '';
    if (installed != version || !await dbFile.exists()) {
      status?.call('Unpacking the dictionary (first launch only)…');
      final gz = await rootBundle.load(_gzAsset);
      final bytes = gz.buffer.asUint8List(gz.offsetInBytes, gz.lengthInBytes);
      final tmpPath = '${dbFile.path}.tmp';
      await Isolate.run(() => gunzipToFile(bytes, tmpPath));
      if (await verFile.exists()) await verFile.delete();
      await File(tmpPath).rename(dbFile.path);
      await verFile.writeAsString(version);
    }
    return openAt(dbFile.path, rules, version: version);
  }

  static DictionaryService openAt(String dbPath, String rulesJson, {String version = ''}) {
    final db = DictionaryDB(dbPath);
    return DictionaryService._(db, Translator(db, Deinflector.fromJson(rulesJson)), version, rulesJson);
  }
}

/// Decompresses gzip [bytes] into [path] in 1 MB chunks (never holds the whole 100 MB database in memory).
Future<void> gunzipToFile(Uint8List bytes, String path) async {
  final out = File(path).openWrite();
  final done = _SinkDone(out);
  final input = gzip.decoder.startChunkedConversion(done);
  const chunk = 1 << 20;
  for (var i = 0; i < bytes.length; i += chunk) {
    input.add(Uint8List.sublistView(bytes, i, i + chunk > bytes.length ? bytes.length : i + chunk));
    await out.flush();
  }
  input.close();
  await out.close();
}

class _SinkDone implements Sink<List<int>> {
  _SinkDone(this._out);
  final IOSink _out;
  @override
  void add(List<int> data) => _out.add(data);
  @override
  void close() {}
}
