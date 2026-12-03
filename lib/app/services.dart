// App-wide services, created once at startup.
import 'package:flutter/foundation.dart';

import '../spike/log.dart';
import '../spike/media_server.dart';
import '../torbox/client.dart';
import 'dictionary_service.dart';
import 'settings.dart';

class AppServices {
  AppServices._(this.settings);
  static late final AppServices instance;

  final AppSettings settings;
  MediaServer? mediaServer;

  /// The dictionary opens in the background (the first launch unpacks it); null until ready.
  final dictionary = ValueNotifier<DictionaryService?>(null);
  final dictionaryStatus = ValueNotifier<String>('Loading the dictionary…');

  TorboxClient? _torbox;
  TorboxClient? get torbox {
    final key = settings.torboxKey;
    if (key.isEmpty) return null;
    if (_torbox?.apiKey != key) _torbox = TorboxClient(key);
    return _torbox;
  }

  static Future<AppServices> init() async {
    final s = AppServices._(await AppSettings.load());
    instance = s;
    try {
      s.mediaServer = await MediaServer.start();
    } catch (e) {
      log('media server failed: $e');
    }
    s._openDictionary();
    return s;
  }

  Future<void> _openDictionary() async {
    final sw = Stopwatch()..start();
    try {
      final d = await DictionaryService.open(status: (m) => dictionaryStatus.value = m);
      if (d == null) {
        dictionaryStatus.value = 'This build has no dictionary.';
        log('dictionary: none bundled');
        return;
      }
      dictionary.value = d;
      dictionaryStatus.value = '';
      log('dictionary ${d.version} ready in ${sw.elapsedMilliseconds} ms');
    } catch (e, st) {
      dictionaryStatus.value = 'Dictionary failed to load: $e';
      log('dictionary failed: $e\n$st');
    }
  }
}
