import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kagayaku_mobile/torbox/client.dart';
import 'package:kagayaku_mobile/torbox/search.dart';

// Trimmed from a real nyaa.si RSS response (2026-12-23).
const _rss = '''<rss xmlns:atom="http://www.w3.org/2005/Atom" xmlns:nyaa="https://nyaa.si/xmlns/nyaa" version="2.0">
	<channel>
		<title>Nyaa - &#34;frieren 1080p&#34; - Torrent File RSS</title>
		<item>
			<title>[AI-Raws] 葬送のフリーレン / Frieren: Beyond Journey`s End S1-S2 BDRip 1080p MKV</title>
				<link>https://nyaa.si/download/2192311.torrent</link>
				<guid isPermaLink="true">https://nyaa.si/view/2192311</guid>
				<pubDate>Tue, 01 Dec 2026 03:54:45 -0000</pubDate>
				<nyaa:seeders>5</nyaa:seeders>
				<nyaa:leechers>3</nyaa:leechers>
				<nyaa:downloads>242</nyaa:downloads>
				<nyaa:infoHash>26d677d7163e1441f8f60bf365e0ac8dbeedc237</nyaa:infoHash>
			<nyaa:categoryId>1_4</nyaa:categoryId>
			<nyaa:category>Anime - Raw</nyaa:category>
			<nyaa:size>70.2 GiB</nyaa:size>
			<nyaa:trusted>No</nyaa:trusted>
			<nyaa:remake>No</nyaa:remake>
			<description><![CDATA[<a href="https://nyaa.si/view/2192311">#2192311</a>]]></description>
		</item>
		<item>
			<title>[Group] Show &amp; Friends - 01 [1080p]</title>
				<guid isPermaLink="true">https://nyaa.si/view/1</guid>
				<pubDate>Fri, 30 Oct 2026 15:32:00 -0000</pubDate>
				<nyaa:seeders>120</nyaa:seeders>
				<nyaa:leechers>3</nyaa:leechers>
				<nyaa:downloads>135</nyaa:downloads>
				<nyaa:infoHash>444D6B7665BF616065D4C3793642BC41C17E767E</nyaa:infoHash>
			<nyaa:category>Anime - English-translated</nyaa:category>
			<nyaa:size>1.4 GiB</nyaa:size>
			<nyaa:trusted>Yes</nyaa:trusted>
			<nyaa:remake>No</nyaa:remake>
		</item>
	</channel>
</rss>''';

void main() {
  test('parses Nyaa RSS', () {
    final r = parseNyaaRss(_rss);
    expect(r, hasLength(2));
    expect(r[0].title, startsWith('[AI-Raws] 葬送のフリーレン'));
    expect(r[0].hash, '26d677d7163e1441f8f60bf365e0ac8dbeedc237');
    expect(r[0].size, (70.2 * (1 << 30)).round());
    expect(r[0].seeders, 5);
    expect(r[0].category, 'Anime - Raw');
    expect(r[0].trusted, isFalse);
    expect(r[0].published, DateTime.utc(2026, 12, 1, 3, 54, 45));
    expect(r[0].viewUrl, 'https://nyaa.si/view/2192311');
    expect(r[1].title, '[Group] Show & Friends - 01 [1080p]');
    expect(r[1].hash, '444d6b7665bf616065d4c3793642bc41c17e767e');
    expect(r[1].trusted, isTrue);
  });

  test('sizes', () {
    expect(parseNyaaSize('512.0 MiB'), 512 << 20);
    expect(parseNyaaSize('3 KiB'), 3072);
    expect(parseNyaaSize('nothing'), 0);
  });

  test('magnet links', () {
    final m = parseMagnet(
      'see magnet:?xt=urn:btih:26D677D7163E1441F8F60BF365E0AC8DBEEDC237&dn=Show%20-%2001&tr=x here',
    );
    expect(m!.hash, '26d677d7163e1441f8f60bf365e0ac8dbeedc237');
    expect(m.name, 'Show - 01');
    expect(m.magnet, startsWith('magnet:?xt=urn:btih:26D677'));
    expect(m.magnet, isNot(contains(' here')));

    expect(parseMagnet('26d677d7163e1441f8f60bf365e0ac8dbeedc237')!.hash, '26d677d7163e1441f8f60bf365e0ac8dbeedc237');
    // Base32 info hash: the same 20 bytes.
    expect(
      parseMagnet('magnet:?xt=urn:btih:E3LHPVYWHYKED6HWBPZWLYFMRW7O3QRX')!.hash,
      '26d677d7163e1441f8f60bf365e0ac8dbeedc237',
    );
    expect(parseMagnet('https://nyaa.si/view/1'), isNull);

    final built = parseMagnet(magnetFor('26d677d7163e1441f8f60bf365e0ac8dbeedc237', 'A & B'))!;
    expect(built.name, 'A & B');
    expect(built.magnet, contains('&tr='));
  });

  test('checkcached answers', () {
    expect(parseCached('{"success":true,"data":[{"hash":"ABC","name":"x"}]}'), {'abc'});
    expect(parseCached('{"success":true,"data":{"abc":{"name":"x"},"DEF":{}}}'), {'abc', 'def'});
    expect(parseCached('{"success":true,"data":null}'), isEmpty);
    expect(parseCached('{"success":true,"data":{}}'), isEmpty);
  });

  test('createtorrent and checkcached requests', () async {
    late http.BaseRequest added;
    String? addedBody;
    final mock = MockClient((req) async {
      if (req.url.path.endsWith('/checkcached')) {
        expect(req.url.queryParameters['hash'], 'aa,bb');
        expect(req.headers['Authorization'], 'Bearer key');
        return http.Response('{"success":true,"data":[{"hash":"bb"}]}', 200);
      }
      added = req;
      addedBody = req.body;
      return http.Response(
        '{"success":true,"detail":"Torrent Added Successfully","data":{"hash":"aa","torrent_id":42}}',
        200,
      );
    });
    final c = TorboxClient('key', client: mock);
    expect(await c.checkCached(['aa', 'bb']), {'bb'});
    expect(await c.addMagnet('magnet:?xt=urn:btih:aa'), 42);
    expect(added.method, 'POST');
    expect(added.url.path, '/v1/api/torrents/createtorrent');
    expect(addedBody, contains('magnet:?xt=urn:btih:aa'));
  });

  test('createtorrent errors carry TorBox\'s detail', () async {
    final c = TorboxClient(
      'key',
      client: MockClient(
        (_) async => http.Response('{"success":false,"error":"ACTIVE_LIMIT","detail":"Too many active"}', 403),
      ),
    );
    expect(c.addMagnet('magnet:?xt=urn:btih:aa'), throwsA(predicate((e) => '$e'.contains('Too many active'))));
  });
}
