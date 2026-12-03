import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kagayaku_mobile/spike/log.dart';
import 'package:kagayaku_mobile/spike/media_server.dart';
import 'package:kagayaku_mobile/torbox/client.dart';
import 'package:kagayaku_mobile/spike/wav.dart';

void main() {
  test('WAV header is valid 16-bit mono PCM', () {
    final wav = encodeWav(Int16List.fromList([0, 1000, -1000]), 24000);
    final b = ByteData.sublistView(wav);
    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    expect(b.getUint16(22, Endian.little), 1);
    expect(b.getUint32(24, Endian.little), 24000);
    expect(b.getUint32(40, Endian.little), 6);
    expect(wav.length, 44 + 6);
    expect(b.getInt16(46, Endian.little), 1000);
  });

  test('log redacts TorBox tokens', () {
    expect(SpikeLog.redact('GET https://x/requestdl?token=abc-123&torrent_id=5'),
        'GET https://x/requestdl?token=***&torrent_id=5');
  });

  test('permalink uses redirect=true and encodes the key', () {
    final url = TorboxClient('a b+c').permalink(12, 3);
    expect(url, contains('token=a+b%2Bc'));
    expect(url, contains('torrent_id=12&file_id=3&redirect=true'));
  });

  test('media server serves registered files and 404s others', () async {
    final server = await MediaServer.start(port: 0);
    server.put('a.wav', Uint8List.fromList([1, 2, 3]), 'audio/wav');
    final client = HttpClient();
    final ok = await (await client.getUrl(Uri.parse(server.url('a.wav')))).close();
    expect(ok.statusCode, 200);
    expect(ok.headers.contentType?.mimeType, 'audio/wav');
    expect(await ok.fold<List<int>>([], (a, b) => a..addAll(b)), [1, 2, 3]);
    final missing = await (await client.getUrl(Uri.parse(server.url('nope.jpg')))).close();
    expect(missing.statusCode, 404);
    await missing.drain<void>();
    client.close();
  });
}
