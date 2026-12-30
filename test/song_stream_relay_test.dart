import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/stream_relay.dart';

typedef Handle = FutureOr<void> Function(HttpRequest request, int index);

final song = Uint8List.fromList(List.generate(200000, (i) => (i * 7) % 251));

/// The `from-to` an upstream was asked for; null without a range.
({int from, int? to})? rangeOf(HttpRequest request) {
  final match = RegExp(
    r'^bytes=(\d+)-(\d*)$',
  ).firstMatch(request.headers.value('range') ?? '');
  return match == null
      ? null
      : (from: int.parse(match.group(1)!), to: int.tryParse(match.group(2)!));
}

/// Answers as a host that serves [bytes] and honors ranges, breaking off
/// after [breakAfter] bytes of the body when given.
Future<void> answer(
  HttpRequest request,
  List<int> bytes, {
  int? breakAfter,
}) async {
  final out = request.response;
  final range = rangeOf(request);
  final from = range?.from ?? 0;
  if (from >= bytes.length) {
    out.statusCode = 416;
    out.headers.set('content-range', 'bytes */${bytes.length}');
    return out.close();
  }
  final wanted = range?.to ?? bytes.length - 1;
  final to = wanted < bytes.length ? wanted : bytes.length - 1;
  if (range != null) {
    out.statusCode = 206;
    out.headers.set('content-range', 'bytes $from-$to/${bytes.length}');
  }
  out.headers.set('content-type', 'application/octet-stream');
  out.contentLength = to - from + 1;
  final body = bytes.sublist(from, to + 1);
  if (breakAfter == null || breakAfter >= body.length) {
    out.add(body);
    return out.close();
  }
  final socket = await out.detachSocket();
  socket.add(body.sublist(0, breakAfter));
  await socket.flush();
  await socket.close();
}

void main() {
  late StreamRelay relay;
  late HttpClient client;
  final closers = <Future<void> Function()>[];
  Future<SongStream> noRenewal(SongStream refused) =>
      throw const SongStreamException(SongStreamFailure.notFound);

  setUp(() {
    relay = StreamRelay(
      songRetryDelays: const [
        Duration(milliseconds: 5),
        Duration(milliseconds: 5),
      ],
      steadyBytes: 1000,
    );
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await relay.dispose();
    for (final close in closers.reversed) {
      await close();
    }
    closers.clear();
  });

  Future<Uri> host(Handle handle) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var count = 0;
    server.listen((request) async {
      try {
        await handle(request, count++);
      } catch (_) {}
    });
    closers.add(() => server.close(force: true));
    return Uri.parse('http://127.0.0.1:${server.port}');
  }

  Future<HttpClientResponse> ask(
    Uri url, {
    String? range,
    String method = 'GET',
  }) async {
    final request = await client.openUrl(method, url);
    if (range != null) request.headers.set('range', range);
    return request.close();
  }

  Future<List<int>> read(HttpClientResponse response) async => [
    await for (final chunk in response) ...chunk,
  ];

  group('a progressive song', () {
    test('its host gets the headers, the engine the type and length', () async {
      late HttpHeaders seen;
      final base = await host((request, _) {
        seen = request.headers;
        return answer(request, song);
      });
      final url = await relay.openSong(
        'song',
        SongStream(
          url: base.resolve('/a'),
          container: 'm4a',
          headers: const {'User-Agent': 'Fixture', 'X-Key': 'k'},
        ),
        renew: noRenewal,
      );
      expect(url.host, '127.0.0.1');
      expect(url.pathSegments.last, 'file.m4a');
      final response = await ask(url);
      expect(response.statusCode, 200);
      expect(response.contentLength, song.length);
      expect(response.headers.value('content-type'), 'audio/mp4');
      expect(response.headers.value('accept-ranges'), 'bytes');
      expect(await read(response), song);
      expect(seen.value('user-agent'), 'Fixture');
      expect(seen.value('x-key'), 'k');
      expect(seen.value('range'), isNull);
      expect(seen.value('accept-encoding'), 'identity');
    });

    test('an engine can ask for any part', () async {
      final base = await host((request, _) => answer(request, song));
      final url = await relay.openSong(
        'song',
        SongStream(url: base, container: 'mp3'),
        renew: noRenewal,
      );
      final middle = await ask(url, range: 'bytes=100-299');
      expect(middle.statusCode, 206);
      expect(
        middle.headers.value('content-range'),
        'bytes 100-299/${song.length}',
      );
      expect(await read(middle), song.sublist(100, 300));
      final open = await ask(url, range: 'bytes=199000-');
      expect(open.contentLength, 1000);
      expect(await read(open), song.sublist(199000));
      final end = await ask(url, range: 'bytes=-10');
      expect(
        end.headers.value('content-range'),
        'bytes 199990-199999/${song.length}',
      );
      expect(await read(end), song.sublist(199990));
      final past = await ask(url, range: 'bytes=200000-');
      expect(past.statusCode, 416);
      expect(past.headers.value('content-range'), 'bytes */200000');
      await past.drain<void>();
      final head = await ask(url, method: 'HEAD');
      expect(head.statusCode, 200);
      expect(head.contentLength, song.length);
      expect(head.headers.value('content-type'), 'audio/mpeg');
    });

    test('the end can be the first part asked for', () async {
      final base = await host((request, _) => answer(request, song));
      final url = await relay.openSong(
        'song',
        SongStream(url: base),
        renew: noRenewal,
      );
      final end = await ask(url, range: 'bytes=-5');
      expect(end.statusCode, 206);
      expect(await read(end), song.sublist(song.length - 5));
    });

    test('a host that ignores ranges still serves parts', () async {
      final base = await host((request, _) {
        request.response
          ..contentLength = song.length
          ..add(song);
        return request.response.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base),
        renew: noRenewal,
      );
      final part = await ask(url, range: 'bytes=5000-5999');
      expect(part.statusCode, 206);
      expect(
        part.headers.value('content-range'),
        'bytes 5000-5999/${song.length}',
      );
      expect(await read(part), song.sublist(5000, 6000));
    });

    test('a body without a length passes through whole', () async {
      final base = await host((request, _) {
        request.response.add(song);
        return request.response.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base),
        renew: noRenewal,
      );
      final response = await ask(url, range: 'bytes=0-');
      expect(response.statusCode, 200);
      expect(await read(response), song);
    });
  });

  group('a host with a limit per request', () {
    Future<(Uri, List<({int from, int? to})?>)> limited({
      bool hidesLength = false,
    }) async {
      final asked = <({int from, int? to})?>[];
      final base = await host((request, _) async {
        final range = rangeOf(request);
        asked.add(range);
        if (hidesLength && range != null) {
          final out = request.response;
          if (range.from >= song.length) {
            out.statusCode = 416;
            return out.close();
          }
          final to = range.to! < song.length ? range.to! : song.length - 1;
          out
            ..statusCode = 206
            ..headers.set('content-range', 'bytes ${range.from}-$to/*')
            ..add(song.sublist(range.from, to + 1));
          return out.close();
        }
        return answer(request, song);
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base, container: 'webm', rangeBytes: 64000),
        renew: noRenewal,
      );
      return (url, asked);
    }

    test('a whole song comes from successive ranges', () async {
      final (url, asked) = await limited();
      final response = await ask(url);
      expect(response.statusCode, 200);
      expect(response.contentLength, song.length);
      expect(response.headers.value('content-type'), 'audio/webm');
      expect(await read(response), song);
      expect(asked, [
        (from: 0, to: 63999),
        (from: 64000, to: 127999),
        (from: 128000, to: 191999),
        (from: 192000, to: 199999),
      ]);
    });

    test('an open and a closed range are cut to it too', () async {
      final (url, asked) = await limited();
      final open = await ask(url, range: 'bytes=100000-');
      expect(open.statusCode, 206);
      expect(open.contentLength, 100000);
      expect(
        open.headers.value('content-range'),
        'bytes 100000-199999/${song.length}',
      );
      expect(await read(open), song.sublist(100000));
      expect(asked, [(from: 100000, to: 163999), (from: 164000, to: 199999)]);
      asked.clear();
      final closed = await ask(url, range: 'bytes=10-70009');
      expect(closed.contentLength, 70000);
      expect(await read(closed), song.sublist(10, 70010));
      expect(asked, [(from: 10, to: 64009), (from: 64010, to: 70009)]);
      asked.clear();
      expect(
        await read(await ask(url, range: 'bytes=0-1')),
        song.sublist(0, 2),
      );
      expect(asked, [(from: 0, to: 1)]);
    });

    test('a hidden length plays to the end all the same', () async {
      final (url, _) = await limited(hidesLength: true);
      final response = await ask(url);
      expect(response.statusCode, 200);
      expect(await read(response), song);
    });
  });

  group('an address that stops working', () {
    for (final status in const [401, 403, 404, 410]) {
      test('$status finds it again and sends the same range', () async {
        final renewed = <SongStream>[];
        final asked = <String>[];
        final base = await host((request, _) {
          asked.add('${request.uri.path} ${request.headers.value('range')}');
          if (request.uri.path == '/old') {
            request.response.statusCode = status;
            return request.response.close();
          }
          return answer(request, song);
        });
        final old = SongStream(url: base.resolve('/old'), container: 'm4a');
        final url = await relay.openSong(
          'song',
          old,
          renew: (refused) async {
            renewed.add(refused);
            return SongStream(url: base.resolve('/new'), container: 'm4a');
          },
        );
        final response = await ask(url, range: 'bytes=50-149');
        expect(response.statusCode, 206);
        expect(await read(response), song.sublist(50, 150));
        expect(renewed, [same(old)]);
        expect(asked, ['/old bytes=50-149', '/new bytes=50-149']);
        expect(relay.songAt('$url')!.url.path, '/new');
      });
    }

    test('a port of this device that closed is asked for again', () async {
      final base = await host((request, _) => answer(request, song));
      final gone = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final old = Uri.parse('http://127.0.0.1:${gone.port}/song');
      await gone.close();
      var renewals = 0;
      final url = await relay.openSong(
        'song',
        SongStream(url: old, container: 'wav'),
        renew: (_) async {
          renewals++;
          return SongStream(url: base.resolve('/song'), container: 'wav');
        },
      );
      final response = await ask(url, range: 'bytes=50-149');
      expect(await read(response), song.sublist(50, 150));
      expect(renewals, 1);
    });

    test('is asked for once by requests refused together', () async {
      var renewals = 0;
      final release = Completer<void>();
      final base = await host((request, _) {
        if (request.uri.path == '/old') {
          request.response.statusCode = 403;
          return request.response.close();
        }
        return answer(request, song);
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base.resolve('/old')),
        renew: (_) async {
          renewals++;
          await release.future;
          return SongStream(url: base.resolve('/new'));
        },
      );
      final bodies = Future.wait([
        for (final range in ['bytes=0-9', 'bytes=10-19'])
          ask(url, range: range).then(read),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      release.complete();
      expect(await bodies, [song.sublist(0, 10), song.sublist(10, 20)]);
      expect(renewals, 1);
    });

    test('a second refusal reaches the engine', () async {
      var renewals = 0;
      final base = await host((request, _) {
        request.response.statusCode = 403;
        return request.response.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base),
        renew: (_) async {
          renewals++;
          return SongStream(url: base.resolve('/again'));
        },
      );
      final response = await ask(url);
      expect(response.statusCode, 403);
      await response.drain<void>();
      expect(renewals, 1);
    });

    test('is not asked for past its expiry', () async {
      final asked = <String>[];
      final base = await host((request, _) {
        asked.add(request.uri.path);
        return answer(request, song);
      });
      var now = DateTime(2026);
      await relay.dispose();
      relay = StreamRelay(now: () => now);
      final url = await relay.openSong(
        'song',
        SongStream(
          url: base.resolve('/old'),
          expiresAt: DateTime(2026, 1, 1, 1),
        ),
        renew: (_) async => SongStream(url: base.resolve('/new')),
      );
      expect((await read(await ask(url, range: 'bytes=0-9'))).length, 10);
      now = DateTime(2026, 1, 1, 2);
      expect((await read(await ask(url, range: 'bytes=10-19'))).length, 10);
      expect(asked, ['/old', '/new']);
    });

    test('a longer file never goes on where another stopped', () async {
      final longer = [...song, 1, 2, 3];
      final base = await host((request, index) {
        if (request.uri.path == '/new') return answer(request, longer);
        if (index == 0) return answer(request, song, breakAfter: 5000);
        request.response.statusCode = 403;
        return request.response.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base.resolve('/old')),
        renew: (_) async => SongStream(url: base.resolve('/new')),
      );
      final got = <int>[];
      await expectLater(() async {
        await for (final chunk in await ask(url)) {
          got.addAll(chunk);
        }
      }(), throwsA(isA<HttpException>()));
      expect(got, song.sublist(0, 5000));
    });
  });

  test('a host that breaks off goes on in the same answer', () async {
    final asked = <({int from, int? to})?>[];
    final base = await host((request, index) {
      asked.add(rangeOf(request));
      return answer(request, song, breakAfter: index < 5 ? 30000 : null);
    });
    final url = await relay.openSong(
      'song',
      SongStream(url: base),
      renew: noRenewal,
    );
    final response = await ask(url);
    expect(response.contentLength, song.length);
    expect(await read(response), song);
    expect(asked, [
      null,
      for (var i = 1; i <= 5; i++) (from: i * 30000, to: 199999),
    ]);
  });

  test('a host that stays broken ends the answer', () async {
    var asked = 0;
    final base = await host((request, _) async {
      asked++;
      (await request.response.detachSocket(writeHeaders: false)).destroy();
    });
    final url = await relay.openSong(
      'song',
      SongStream(url: base),
      renew: noRenewal,
    );
    final response = await ask(url);
    expect(response.statusCode, 502);
    await response.drain<void>();
    expect(asked, 3);
  });

  test('two sessions of one song end apart', () async {
    final base = await host((request, _) => answer(request, song));
    final stream = SongStream(url: base);
    final playing = await relay.openSong('song', stream, renew: noRenewal);
    final queued = await relay.openSong('song', stream, renew: noRenewal);
    expect(playing, isNot(queued));
    expect(await relay.reaches('$playing'), isTrue);
    await relay.close('$queued');
    expect(await relay.reaches('$queued'), isFalse);
    expect((await ask(queued)).statusCode, 404);
    expect(await read(await ask(playing)), song);
  });

  group('an HLS song', () {
    test('reads playlists and parts with the headers of its host', () async {
      final foreign = <String?>[];
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      other.listen((request) {
        foreign
          ..add(request.headers.value('cookie'))
          ..add(request.headers.value('referer'));
        request.response.add([9, 9]);
        unawaited(request.response.close());
      });
      closers.add(() => other.close(force: true));
      final seen = <String, String?>{};
      final base = await host((request, _) {
        seen[request.uri.path] = request.headers.value('cookie');
        final out = request.response;
        switch (request.uri.path) {
          case '/main.m3u8':
            out.write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlist.m3u8\n');
          case '/list.m3u8':
            out.write(
              '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\na.m4s\n'
              '#EXTINF:4,\nhttp://localhost:${other.port}/b.m4s\n'
              '#EXT-X-ENDLIST\n',
            );
          default:
            out.add([1, 2, 3]);
        }
        return out.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(
          url: base.resolve('/main.m3u8'),
          isHls: true,
          headers: const {
            'Cookie': 'c=1',
            'Referer': 'https://example.invalid',
          },
        ),
        renew: noRenewal,
      );
      expect(StreamRelay.isSongPlaylist('$url'), isTrue);
      Future<List<String>> lines(Uri url) async =>
          String.fromCharCodes(await read(await ask(url))).split('\n');
      final list = Uri.parse(
        (await lines(url)).firstWhere((line) => line.startsWith('http')),
      );
      final parts = (await lines(
        list,
      )).where((line) => line.startsWith('http')).map(Uri.parse).toList();
      expect(await read(await ask(parts[0])), [1, 2, 3]);
      expect(await read(await ask(parts[1])), [9, 9]);
      expect(seen.values, everyElement('c=1'));
      expect(foreign, [null, 'https://example.invalid']);
    });

    test('a refused part comes from the new address', () async {
      var renewals = 0;
      final base = await host((request, _) {
        final out = request.response;
        final [folder, file] = request.uri.pathSegments;
        if (file == 'main.m3u8') {
          out.write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlist.m3u8\n');
        } else if (file == 'list.m3u8') {
          out.write('#EXTM3U\n#EXTINF:4,\n${folder}1.ts\n${folder}2.ts\n');
        } else if (folder == 'old') {
          out.statusCode = 403;
        } else {
          out.write(file);
        }
        return out.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base.resolve('/old/main.m3u8'), isHls: true),
        renew: (_) async {
          renewals++;
          return SongStream(url: base.resolve('/new/main.m3u8'), isHls: true);
        },
      );
      Future<List<Uri>> entries(Uri url) async => [
        for (final line in String.fromCharCodes(
          await read(await ask(url)),
        ).split('\n'))
          if (line.startsWith('http')) Uri.parse(line),
      ];
      final parts = await entries((await entries(url)).single);
      expect(
        [
          for (final part in parts)
            String.fromCharCodes(await read(await ask(part))),
        ],
        ['new1.ts', 'new2.ts'],
      );
      expect(renewals, 1);
    });

    test('a playlist that came with the answer asks no host', () async {
      final asked = <String>[];
      var renewals = 0;
      final base = await host((request, _) {
        final path = request.uri.path;
        asked.add(path);
        final out = request.response;
        // The second part is refused at the old address.
        if (path == '/old/2.mp4') {
          out.statusCode = 403;
        } else {
          out.write(path);
        }
        return out.close();
      });
      SongStream song(String at) => SongStream(
        url: base.resolve('/$at/0.mp4'),
        isHls: true,
        playlist:
            '#EXTM3U\n#EXT-X-MAP:URI="${base.resolve('/$at/0.mp4')}"\n'
            '#EXTINF:4,\n${base.resolve('/$at/1.mp4')}\n'
            '#EXTINF:4,\n${base.resolve('/$at/2.mp4')}\n#EXT-X-ENDLIST\n',
      );
      final url = await relay.openSong(
        'song',
        song('old'),
        renew: (_) async {
          renewals++;
          return song('new');
        },
      );
      expect(StreamRelay.isSongPlaylist('$url'), isTrue);
      final text = String.fromCharCodes(await read(await ask(url)));
      expect(asked, isEmpty);
      expect(text, contains('#EXT-X-ENDLIST'));
      expect(text, isNot(contains('/old/')));
      final parts = [
        for (final match in RegExp(r'http://[^"\s]+').allMatches(text))
          Uri.parse(match.group(0)!),
      ];
      expect(parts, hasLength(3));
      expect(
        [
          for (final part in parts)
            String.fromCharCodes(await read(await ask(part))),
        ],
        ['/old/0.mp4', '/old/1.mp4', '/new/2.mp4'],
      );
      expect(renewals, 1);
      // The playlist is still one, and its parts are the new ones.
      expect(
        String.fromCharCodes(await read(await ask(url))),
        startsWith('#EXTM3U'),
      );
      expect(
        String.fromCharCodes(await read(await ask(parts[0]))),
        '/new/0.mp4',
      );
    });

    test('a refused playlist is read from the new address', () async {
      final base = await host((request, _) {
        if (request.uri.path == '/old.m3u8') {
          request.response.statusCode = 410;
        } else {
          request.response.write('#EXTM3U\n#EXTINF:4,\na.ts\n');
        }
        return request.response.close();
      });
      final url = await relay.openSong(
        'song',
        SongStream(url: base.resolve('/old.m3u8'), isHls: true),
        renew: (_) async =>
            SongStream(url: base.resolve('/new.m3u8'), isHls: true),
      );
      final response = await ask(url);
      expect(response.statusCode, 200);
      expect(String.fromCharCodes(await read(response)), contains('.ts'));
    });
  });

  test('a server the system closed is bound again', () async {
    final sockets = <ServerSocket>[];
    await relay.dispose();
    await IOOverrides.runZoned(
      () async {
        final base = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        base.listen((request) => unawaited(answer(request, song)));
        closers.add(() => base.close(force: true));
        final address = Uri.parse('http://127.0.0.1:${base.port}');
        relay = StreamRelay(checksServer: true);
        sockets.clear();
        final before = await relay.openSong(
          'song',
          SongStream(url: address),
          renew: noRenewal,
        );
        expect(await relay.reaches('$before'), isTrue);
        await sockets.single.close();
        expect(await relay.reaches('$before'), isFalse);
        final after = await relay.openSong(
          'song',
          SongStream(url: address),
          renew: noRenewal,
        );
        expect(await relay.reaches('$after'), isTrue);
        expect(await relay.reaches('$before'), isFalse);
        expect(await read(await ask(after)), song);
      },
      serverSocketBind:
          (
            address,
            port, {
            int backlog = 0,
            bool v6Only = false,
            bool shared = false,
          }) async {
            final socket = await IOOverrides.runWithIOOverrides(
              () => ServerSocket.bind(
                address,
                port,
                backlog: backlog,
                v6Only: v6Only,
                shared: shared,
              ),
              _Plain(),
            );
            sockets.add(socket);
            return socket;
          },
    );
  });
}

base class _Plain extends IOOverrides {}
