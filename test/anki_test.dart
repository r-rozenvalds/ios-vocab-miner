import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kagayaku_mobile/anki/card_queue.dart';
import 'package:kagayaku_mobile/anki/media.dart';
import 'package:kagayaku_mobile/core/anki/template.dart';
import 'package:kagayaku_mobile/core/dictionary/dictionary_db.dart';

Uint8List floatStereoWav(List<(double, double)> frames, int rate) {
  final b = ByteData(44 + frames.length * 8);
  void str(int o, String s) => s.codeUnits.asMap().forEach((i, c) => b.setUint8(o + i, c));
  str(0, 'RIFF');
  b.setUint32(4, 0xFFFFFFFF, Endian.little); // unfinished
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 3, Endian.little); // IEEE float
  b.setUint16(22, 2, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 8, Endian.little);
  b.setUint16(32, 8, Endian.little);
  b.setUint16(34, 32, Endian.little);
  str(36, 'data');
  b.setUint32(40, 0, Endian.little); // unfinished
  for (var i = 0; i < frames.length; i++) {
    b.setFloat32(44 + i * 8, frames[i].$1, Endian.little);
    b.setFloat32(48 + i * 8, frames[i].$2, Endian.little);
  }
  return b.buffer.asUint8List();
}

TermEntry entry() => TermEntry(expression: '食べる', reading: 'たべる', dictionary: 'JMdict', rules: 'v1', termTags: '')
  ..senses.add(('v1', ['to eat']));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizeWav: unfinished float stereo becomes 16-bit mono', () {
    final out = normalizeWav(floatStereoWav([(0.5, 0.5), (1.0, -1.0), (-1.0, -1.0)], 22050));
    final b = ByteData.sublistView(out);
    expect(b.getUint16(20, Endian.little), 1);
    expect(b.getUint16(22, Endian.little), 1);
    expect(b.getUint32(24, Endian.little), 22050);
    expect(b.getUint32(40, Endian.little), 6);
    expect([for (var i = 0; i < 3; i++) b.getInt16(44 + i * 2, Endian.little)], [16384, 0, -32767]);
  });

  test("normalizeWav: mpv's ao=pcm output (extensible header, cut short)", () {
    final out = normalizeWav(File('test/fixtures/mpv_pcm_head.wav').readAsBytesSync());
    final b = ByteData.sublistView(out);
    expect(b.getUint32(24, Endian.little), 24000);
    expect(b.getUint32(40, Endian.little), 4868 - 68);
  });

  test('scaleScreenshot shrinks to 640 px wide JPG', () async {
    final big = img.encodeJpg(img.Image(width: 1920, height: 1080));
    final small = img.decodeJpg(await scaleScreenshot(Uint8List.fromList(big)))!;
    expect((small.width, small.height), (640, 360));
  });

  test('queued card fields: media tokens become URLs, missing media becomes empty', () {
    final card = CardData(entry: entry(), sentence: 'ご飯を食べた', wordStart: 3, wordLen: 3, translation: 'I ate.');
    final fields = renderQueuedFields(hiyouFields, card);
    expect(fields['Front sentence'], 'ご飯を<strong>食べた</strong>');
    expect(fields['Back-Image'], mediaToken('screenshot'));
    final q = QueuedCard(
      id: 'abc', word: '食べる', sentence: card.sentence, fields: fields, deck: 'Mining', noteType: 'hiyou',
      tags: ['kagayaku', tagify('Bocchi the Rock!: Re')], media: {'screenshot': 'kgy_abc_screenshot.jpg'},
    );
    final uri = q.addNoteUri((f) => 'http://127.0.0.1:8787/m/$f');
    final p = uri.queryParameters;
    expect(uri.toString(), startsWith('anki://x-callback-url/addnote?'));
    expect(p['type'], 'hiyou');
    expect(p['deck'], 'Mining');
    expect(p['fldBack-Image'], 'http://127.0.0.1:8787/m/kgy_abc_screenshot.jpg');
    expect(p['fldBack-audio'], '');
    expect(p['fldBack translation'], 'I ate.');
    expect(p['tags'], 'kagayaku Bocchi_the_Rock!_Re');
    expect(p['x-success'], 'kagayaku://anki/added?id=abc');
    expect(QueuedCard.fromJson(q.toJson()).toJson(), q.toJson());
  });

  test('queue: card becomes ready when its media jobs finish, survives a reload', () async {
    final dir = await Directory.systemTemp.createTemp('kgyq');
    final q = CardQueue(dir, null);
    await q.load();
    final c = QueuedCard(id: 'x1', word: 'w', sentence: 's', fields: {'F': mediaToken('word-audio')}, deck: 'd', noteType: 't', tags: []);
    q.add(c, {
      'word-audio': Future.value((Uint8List.fromList([1, 2]), 'wav')),
      'sentence-audio': Future.error(StateError('network')),
    });
    expect(c.status, CardStatus.preparing);
    await Future.delayed(const Duration(milliseconds: 200));
    expect(c.status, CardStatus.ready);
    expect(c.media, {'word-audio': 'kgy_x1_word-audio.wav'});
    expect(c.error, 'no sentence-audio');
    expect(File('${dir.path}/media/kgy_x1_word-audio.wav').readAsBytesSync(), [1, 2]);
    final again = CardQueue(dir, null);
    await again.load();
    expect(again.cards.single.status, CardStatus.ready);
    expect(again.handleLink(Uri.parse('kagayaku://anki/added?id=x1')), isTrue);
    await dir.delete(recursive: true);
  });
}
