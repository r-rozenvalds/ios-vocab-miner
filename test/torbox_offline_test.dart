import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kagayaku_mobile/torbox/client.dart';

const _list = '{"success":true,"data":[{"id":7,"name":"Show","size":10,"download_state":"cached",'
    '"files":[{"id":1,"name":"Show/Show - 01.mkv","short_name":"Show - 01.mkv","size":10,"mimetype":"video/x-matroska"}]}]}';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('kgy_tb'));
  tearDown(() async => dir.delete(recursive: true));

  test('mylist falls back to the saved copy when offline', () async {
    var online = true;
    var subRequests = 0;
    final mock = MockClient((req) async {
      if (!online) throw const SocketException('offline');
      if (req.url.path.endsWith('/mylist')) return http.Response(_list, 200);
      subRequests++;
      return http.Response.bytes([1, 2, 3], 200);
    });
    final c = TorboxClient('key', client: mock, cacheDir: dir);
    expect((await c.myList()).single.files.single.name, 'Show - 01.mkv');
    expect(c.offlineSince, isNull);
    expect(await c.download(7, 2), [1, 2, 3]);

    online = false;
    final saved = await c.myList();
    expect(saved.single.id, 7);
    expect(c.offlineSince, isNotNull);
    expect(await c.download(7, 2), [1, 2, 3]); // from disk
    expect(subRequests, 1);
  });

  test('offline without a saved copy still fails', () async {
    final c = TorboxClient('key', client: MockClient((_) async => throw const SocketException('offline')), cacheDir: dir);
    expect(c.myList(), throwsA(isA<SocketException>()));
  });
}
