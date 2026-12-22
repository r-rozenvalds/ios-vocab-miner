// App-wide services, created once at startup.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../anki/card_queue.dart';
import '../anki/media.dart';

import '../spike/log.dart';
import '../spike/media_server.dart';
import '../torbox/client.dart';
import 'dictionary_service.dart';
import 'downloads.dart';
import 'library.dart';
import 'library_art.dart';
import 'known_service.dart';
import 'settings.dart';

class AppServices {
  AppServices._(this.settings);
  static late final AppServices instance;

  final AppSettings settings;
  MediaServer? mediaServer;
  late final CardQueue cards;
  late final SentenceClipper clipper;
  late final KnownWordsService known;
  late final DownloadService downloads;
  late final Directory supportDir;
  late final LibraryArt art;

  /// The library as last loaded (for the history to find an episode again).
  final shows = ValueNotifier<List<Show>?>(null);

  /// A magnet link opened in another app (Safari etc.), waiting for the library screen to offer adding it.
  final incomingMagnet = ValueNotifier<String?>(null);
  final voice = WordVoice();

  /// The dictionary opens in the background (the first launch unpacks it); null until ready.
  final dictionary = ValueNotifier<DictionaryService?>(null);
  final dictionaryStatus = ValueNotifier<String>('Loading the dictionary…');

  TorboxClient? _torbox;
  TorboxClient? get torbox {
    final key = settings.torboxKey;
    if (key.isEmpty) return null;
    if (_torbox?.apiKey != key) _torbox = TorboxClient(key, cacheDir: Directory('${supportDir.path}/torbox'));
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
    final support = await getApplicationSupportDirectory();
    s.supportDir = support;
    s.cards = CardQueue(Directory('${support.path}/cards'), s.mediaServer);
    await s.cards.load();
    s.downloads = DownloadService(support, s.settings);
    try {
      await s.downloads.start().timeout(const Duration(seconds: 10));
    } catch (e) {
      log('downloads failed to start: $e');
    }
    s.art = LibraryArt(support, s.settings);
    s.known = KnownWordsService(support, s.settings);
    await s.known.load();
    s.clipper = SentenceClipper(Directory('${(await getTemporaryDirectory()).path}/clips'));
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
      known.attachDictionary(d.db.path);
      dictionaryStatus.value = '';
      log('dictionary ${d.version} ready in ${sw.elapsedMilliseconds} ms');
    } catch (e, st) {
      dictionaryStatus.value = 'Dictionary failed to load: $e';
      log('dictionary failed: $e\n$st');
    }
  }
}
