// Mined cards wait here until they're sent to AnkiMobile. Each card's media is made in the background (screenshot,
// word audio, sentence clip); sending opens AnkiMobile's addnote URL once per card and waits for its x-success link
// back to Kagayaku before the next one. The queue survives restarts (cards.json + media files).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/background.dart';
import '../core/anki/template.dart';
import '../spike/log.dart';
import '../spike/media_server.dart';

enum CardStatus { preparing, ready, sending, sent, failed }

/// Placeholders put in the rendered fields where media URLs go; replaced (or emptied) when the card is sent.
const mediaKeys = ['screenshot', 'sentence-audio', 'word-audio'];
String mediaToken(String key) => '@@kagayaku:$key@@';

class QueuedCard {
  QueuedCard({
    required this.id,
    required this.word,
    required this.sentence,
    required this.fields,
    required this.deck,
    required this.noteType,
    required this.tags,
    Map<String, String>? media,
    Set<String>? pending,
    this.status = CardStatus.preparing,
    this.error = '',
    int? created,
    this.torrentId,
    this.fileId,
    this.timestampMs,
    this.show = '',
    this.episodeTitle = '',
  })  : media = media ?? {},
        pending = pending ?? {},
        created = created ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  final String word, sentence; // for the queue list
  final Map<String, String> fields; // field name -> HTML, with media tokens
  final String deck, noteType;
  final List<String> tags;
  final Map<String, String> media; // media key -> file name (in the queue's media dir)
  final Set<String> pending; // media still being made
  CardStatus status;
  String error;
  final int created;
  // Where it was mined, for the history (jump back to the moment).
  final int? torrentId, fileId, timestampMs;
  final String show, episodeTitle;

  Map<String, dynamic> toJson() => {
        'id': id, 'word': word, 'sentence': sentence, 'fields': fields, 'deck': deck, 'type': noteType, //
        'tags': tags, 'media': media, 'status': status.name, 'error': error, 'created': created,
        if (torrentId != null) 'torrent': torrentId,
        if (fileId != null) 'file': fileId,
        if (timestampMs != null) 'ts': timestampMs,
        'show': show, 'episode': episodeTitle,
      };

  factory QueuedCard.fromJson(Map<String, dynamic> j) => QueuedCard(
        id: j['id'] as String,
        word: (j['word'] ?? '') as String,
        sentence: (j['sentence'] ?? '') as String,
        fields: (j['fields'] as Map).cast<String, String>(),
        deck: j['deck'] as String,
        noteType: j['type'] as String,
        tags: (j['tags'] as List).cast<String>(),
        media: (j['media'] as Map).cast<String, String>(),
        status: CardStatus.values.byName(j['status'] as String),
        error: (j['error'] ?? '') as String,
        created: j['created'] as int?,
        torrentId: j['torrent'] as int?,
        fileId: j['file'] as int?,
        timestampMs: j['ts'] as int?,
        show: (j['show'] ?? '') as String,
        episodeTitle: (j['episode'] ?? '') as String,
      );

  /// The addnote URL, with media tokens replaced by [url] for media that exists and removed for media that doesn't.
  Uri addNoteUri(String Function(String fileName) url) {
    String fill(String v) {
      for (final k in mediaKeys) {
        final f = media[k];
        v = v.replaceAll(mediaToken(k), f == null ? '' : url(f));
      }
      return v;
    }

    final q = <String, String>{
      'type': noteType,
      'deck': deck,
      for (final e in fields.entries) 'fld${e.key}': fill(e.value),
      if (tags.isNotEmpty) 'tags': tags.join(' '),
      'dupes': '1',
      'x-success': 'kagayaku://anki/added?id=$id',
    };
    final query = q.entries.map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}').join('&');
    return Uri.parse('anki://x-callback-url/addnote?$query');
  }
}

String tagify(String name) => name.replaceAll(RegExp(r'[\s:"]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '').characters.take(60).toString();

class CardQueue extends ChangeNotifier with WidgetsBindingObserver {
  CardQueue(this.dir, this.server);
  final Directory dir; // cards.json + media/
  final MediaServer? server;
  final List<QueuedCard> cards = [];
  bool sending = false;
  Completer<bool>? _waiting; // the card being sent: completes on x-success (true) or on returning without it
  String? _waitingId;
  Timer? _resumeTimer;

  File get _file => File('${dir.path}/cards.json');
  Directory get mediaDir => Directory('${dir.path}/media');

  Iterable<QueuedCard> get unsent => cards.where((c) => c.status != CardStatus.sent);
  int get readyCount => cards.where((c) => c.status == CardStatus.ready || c.status == CardStatus.failed).length;

  Future<void> load() async {
    WidgetsBinding.instance.addObserver(this);
    await mediaDir.create(recursive: true);
    if (!await _file.exists()) return;
    try {
      final list = jsonDecode(await _file.readAsString()) as List;
      cards.addAll(list.map((j) => QueuedCard.fromJson((j as Map).cast<String, dynamic>())));
      for (final c in cards) {
        // Media jobs don't survive a restart: send what was made.
        if (c.status == CardStatus.preparing || c.status == CardStatus.sending) c.status = CardStatus.ready;
      }
    } catch (e) {
      log('card queue: cards.json unreadable: $e');
    }
  }

  Future<void> _saving = Future.value();

  /// Saves are chained: two at once would race on the temp file.
  Future<void> _save() => _saving = _saving.then((_) => _write()).catchError((Object e) => log('card queue: save failed: $e'));

  Future<void> _write() async {
    // Keep sent cards for the mining history, at most 1000 (no media, so they're small).
    final sent = cards.where((c) => c.status == CardStatus.sent).toList();
    if (sent.length > 1000) {
      for (final c in sent.take(sent.length - 1000)) {
        cards.remove(c);
      }
    }
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(cards.map((c) => c.toJson()).toList()));
    await tmp.rename(_file.path);
  }

  /// Adds a card whose media is still being made: each job returns the file bytes and extension.
  void add(QueuedCard card, Map<String, Future<(Uint8List, String)>> jobs) {
    card.pending.addAll(jobs.keys);
    card.status = jobs.isEmpty ? CardStatus.ready : CardStatus.preparing;
    cards.add(card);
    _save();
    notifyListeners();
    log('card ${card.id} queued: ${card.word} (${jobs.keys.join(', ')})');
    for (final e in jobs.entries) {
      e.value.then((r) async {
        final name = 'kgy_${card.id}_${e.key}.${r.$2}';
        await File('${mediaDir.path}/$name').writeAsBytes(r.$1, flush: true);
        card.media[e.key] = name;
      }).catchError((Object err) {
        log('card ${card.id}: ${e.key} failed: $err');
        card.error = [if (card.error.isNotEmpty) card.error, 'no ${e.key}'].join(', ');
      }).whenComplete(() {
        card.pending.remove(e.key);
        if (card.pending.isEmpty && card.status == CardStatus.preparing) card.status = CardStatus.ready;
        _save();
        notifyListeners();
      });
    }
  }

  void remove(QueuedCard c) {
    cards.remove(c);
    _deleteMedia(c);
    _save();
    notifyListeners();
  }

  void _deleteMedia(QueuedCard c) {
    for (final f in c.media.values) {
      final file = File('${mediaDir.path}/$f');
      file.delete().then((_) {}, onError: (_) {});
    }
  }

  /// Sends every ready card, one AnkiMobile round trip each. Cards still preparing wait for the next send.
  Future<String> sendAll() async {
    if (sending) return 'Already sending';
    final srv = server;
    if (srv == null) return 'The media server is not running';
    final todo = cards.where((c) => c.status == CardStatus.ready || c.status == CardStatus.failed).toList();
    if (todo.isEmpty) return 'Nothing ready to send';
    sending = true;
    notifyListeners();
    var sent = 0;
    try {
      for (final c in todo) {
        for (final f in c.media.values) {
          final file = File('${mediaDir.path}/$f');
          if (await file.exists()) srv.put(f, await file.readAsBytes(), f.endsWith('.jpg') ? 'image/jpeg' : 'audio/wav');
        }
        c.status = CardStatus.sending;
        notifyListeners();
        _waiting = Completer<bool>();
        _waitingId = c.id;
        log('card ${c.id}: opening AnkiMobile');
        // iOS would suspend Kagayaku (and its media server) as soon as AnkiMobile opens.
        await BackgroundTask.begin();
        final bool opened, ok;
        try {
          opened = await launchUrl(c.addNoteUri(srv.url), mode: LaunchMode.externalApplication);
          ok = opened && await _waiting!.future.timeout(const Duration(minutes: 2), onTimeout: () => false);
        } finally {
          await BackgroundTask.end();
        }
        _waiting = null;
        _waitingId = null;
        if (ok) {
          c.status = CardStatus.sent;
          sent++;
          // AnkiMobile has downloaded the media by the time it calls back; keep the files a little longer anyway.
          Future.delayed(const Duration(minutes: 1), () => _deleteMedia(c));
        } else {
          c.status = CardStatus.failed;
          final fetched = c.media.values.where(srv.served.contains).length;
          c.error = !opened
              ? 'AnkiMobile is not installed'
              : c.media.isNotEmpty && fetched == 0
                  ? 'AnkiMobile could not download the media'
                  : 'AnkiMobile did not confirm (cancelled?)';
          log('card ${c.id}: AnkiMobile downloaded $fetched of ${c.media.length} media files');
          log('card ${c.id}: ${c.error}');
          await _save();
          notifyListeners();
          break; // don't bounce through AnkiMobile for the rest
        }
        await _save();
        notifyListeners();
      }
    } finally {
      sending = false;
      notifyListeners();
    }
    return sent == todo.length ? 'Sent $sent card${sent == 1 ? '' : 's'}' : 'Sent $sent of ${todo.length}';
  }

  /// kagayaku://anki/added?id=… from AnkiMobile.
  bool handleLink(Uri uri) {
    if (uri.scheme != 'kagayaku' || uri.host != 'anki') return false;
    final id = uri.queryParameters['id'];
    log('card $id: AnkiMobile says ${uri.path}');
    if (id != null && id == _waitingId) _waiting?.complete(uri.path == '/added');
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in Kagayaku without the x-success link (the link arrives just before "resumed"): the user cancelled.
    if (state == AppLifecycleState.resumed && _waiting != null) {
      _resumeTimer?.cancel();
      _resumeTimer = Timer(const Duration(seconds: 4), () {
        if (_waiting != null && !_waiting!.isCompleted) _waiting!.complete(false);
      });
    }
  }
}

/// The card's fields, rendered for AnkiMobile with media tokens in place of the URLs.
Map<String, String> renderQueuedFields(Map<String, String> mapping, CardData card) => renderFields(
      mapping,
      CardData(
        entry: card.entry,
        sentence: card.sentence,
        wordStart: card.wordStart,
        wordLen: card.wordLen,
        translation: card.translation,
        screenshot: mediaToken('screenshot'),
        wordAudio: mediaToken('word-audio'),
        sentenceAudio: mediaToken('sentence-audio'),
        source: card.source,
        timestampMs: card.timestampMs,
        extra: card.extra,
      ),
      media: MediaMode.url,
    );
