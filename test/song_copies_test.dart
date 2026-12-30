import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/relay_stream_gateway.dart';
import 'package:mornye/services/streaming/song_copies.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';

final _bytes = Uint8List.fromList(List.generate(200000, (i) => (i * 7) % 251));

SongStream _stream({
  String provider = 'example-a',
  List<SongStreamAttempt> attempts = const [],
  bool isHls = false,
  Uri? url,
}) => SongStream(
  url: url ?? Uri.parse('https://media.example.invalid/secret-token'),
  isHls: isHls,
  headers: const {'Authorization': 'secret-key'},
  container: 'm4a',
  codec: 'mp4a',
  bitrate: 128000,
  duration: const Duration(seconds: 200),
  provider: provider,
  providerName: 'Example A',
  quality: 'best',
  attempts: attempts,
);

SongStreamPlan _plan([
  String quality = '',
  List<String> providers = const ['example-a', 'example-b'],
]) => (quality: quality, providers: providers);

Extension _extension(String id) => Extension.fromJson({
  'id': id,
  'name': id,
  'display_name': id,
  'version': '1.0.0',
  'enabled': true,
  'status': 'loaded',
  'has_download_provider': true,
  'capabilities': {'streaming': true},
});

PlayableMedia _song(String id) => PlayableMedia.streamedFromTrack(
  Track(
    id: id,
    source: 'example-a',
    name: id,
    artistName: 'Artist',
    albumName: 'Album',
    duration: 200,
  ),
);

void main() {
  late Directory folder;
  late SongCopies copies;

  SongCopies open() => SongCopies(directory: () async => folder);

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('song-copies-');
    copies = open();
    await copies.resize(1 << 20);
  });

  tearDown(() async {
    await copies.flush();
    folder.deleteSync(recursive: true);
  });

  Future<void> keep(
    String source, {
    SongStream? stream,
    String quality = '',
    int size = 1000,
  }) async {
    final writer = copies.write(source, stream ?? _stream(), quality)!;
    await writer.add(0, _bytes.sublist(0, size), size);
    await writer.close();
  }

  List<String> files() => [
    for (final entity in folder.listSync())
      if (!entity.path.contains('index.json')) entity.path,
  ];

  group('A song is kept', () {
    test('once every part was read, in any order', () async {
      final writer = copies.write('a', _stream(), '')!;
      await writer.add(600, _bytes.sublist(600, 1000), 1000);
      await writer.add(0, _bytes.sublist(0, 300), 1000);
      await writer.add(200, _bytes.sublist(200, 500), 1000);
      expect(writer.copy, isNull);
      expect(await copies.find('a'), isNull);
      await writer.add(500, _bytes.sublist(500, 600), 1000);
      expect(await writer.copy!.file.readAsBytes(), _bytes.sublist(0, 1000));
      expect((await copies.find('a', plan: _plan()))!.size, 1000);
    });

    test('never in part', () async {
      final writer = copies.write('a', _stream(), '')!;
      await writer.add(0, _bytes.sublist(0, 999), 1000);
      expect(files(), hasLength(1));
      await writer.close();
      expect(files(), isEmpty);
      // What arrives after the end is not taken.
      await writer.add(999, _bytes.sublist(999, 1000), 1000);
      expect(files(), isEmpty);
    });

    test('not when it is too long, or of unknown length', () async {
      final long = copies.write('a', _stream(), '')!;
      await long.add(0, _bytes, copies.maxBytes);
      final unknown = copies.write('b', _stream(), '')!;
      await unknown.add(0, _bytes, null);
      expect(files(), isEmpty);
      expect(copies.write('c', _stream(isHls: true), ''), isNull);
    });

    test('across runs, without its address or keys', () async {
      await keep('a');
      await copies.flush();
      final index = File('${folder.path}/index.json').readAsStringSync();
      expect(index, isNot(contains('secret')));
      File('${folder.path}/left-over.part').writeAsStringSync('half');

      copies = open();
      await copies.resize(1 << 20);
      expect(files(), hasLength(1));
      final copy = (await copies.find('a', plan: _plan()))!;
      expect(copy.stream.providerName, 'Example A');
      expect(copy.stream.container, 'm4a');
      expect(copy.stream.bitrate, 128000);
      expect(copy.stream.duration, const Duration(seconds: 200));
    });
  });

  test('the songs played longest ago make room', () async {
    await copies.resize(3000);
    await keep('a');
    await keep('b');
    await keep('c');
    await copies.find('a');
    await keep('d');
    expect(await copies.find('b'), isNull);
    for (final source in ['a', 'c', 'd']) {
      expect(await copies.find(source), isNotNull, reason: source);
    }
    await copies.resize(0);
    expect(files(), isEmpty);
    expect(await copies.find('a'), isNull);
    expect(copies.write('a', _stream(), ''), isNull);
  });

  test('a file the system cleared is forgotten', () async {
    await keep('a');
    File(files().single).deleteSync();
    expect(await copies.find('a'), isNull);
    expect(copies.holds('a'), isFalse);
  });

  group('A copy plays in place of a stream', () {
    test('of the same quality or less', () async {
      await keep('a', quality: 'high');
      expect(await copies.find('a', plan: _plan('high')), isNotNull);
      expect(await copies.find('a', plan: _plan('low')), isNotNull);
      expect(await copies.find('a', plan: _plan()), isNull);
      expect(await copies.find('a'), isNotNull);
      await keep('b', quality: 'own-option');
      expect(await copies.find('b', plan: _plan('own-option')), isNotNull);
      expect(await copies.find('b', plan: _plan('low')), isNull);
    });

    test('from the extension asked first', () async {
      await keep('a');
      expect(
        await copies.find('a', plan: _plan('', ['example-b', 'example-a'])),
        isNull,
      );
      expect(await copies.find('a', plan: _plan('', ['example-b'])), isNull);
    });

    test('from the next one when those before do not have the song', () async {
      SongStream second(String reason) => _stream(
        provider: 'example-b',
        attempts: [SongStreamAttempt('example-a', reason)],
      );
      await keep('a', stream: second('not_found'));
      expect(await copies.find('a', plan: _plan()), isNotNull);
      // One that only failed then may answer now.
      await keep('b', stream: second('rate_limit'));
      expect(await copies.find('b', plan: _plan()), isNull);
    });
  });

  group('The gateway', () {
    late HttpServer host;
    late HttpClient client;
    late SongStreamResolver songs;
    late RelayStreamGateway gateway;
    late void Function() disconnect;
    var asked = 0;
    var served = 0;
    var offline = false;
    var quality = '';
    // Where the host stops answering a request for the whole song.
    int? stall;
    final ranges = <String?>[];

    setUp(() async {
      (asked, served, offline) = (0, 0, false);
      (quality, stall) = ('', null);
      ranges.clear();
      host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      host.listen((request) {
        served++;
        final range = request.headers.value('range');
        ranges.add(range);
        final from = int.tryParse(
          RegExp(r'^bytes=(\d+)-').firstMatch(range ?? '')?.group(1) ?? '',
        );
        if (from != null && from > 0) {
          final last = _bytes.length - 1;
          request.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $from-$last/${last + 1}')
            ..contentLength = last + 1 - from
            ..add(_bytes.sublist(from))
            ..close().ignore();
          return;
        }
        if (stall case final stall?) {
          request.response
            ..bufferOutput = false
            ..contentLength = _bytes.length
            ..add(_bytes.sublist(0, stall));
          return;
        }
        request.response
          ..contentLength = _bytes.length
          ..add(_bytes)
          ..close().ignore();
      });
      client = HttpClient();
      songs = SongStreamResolver(
        ask: (request, _) async {
          asked++;
          if (offline) throw const SocketException('offline');
          return {
            'success': true,
            'provider': request['service'],
            'provider_name': 'Example A',
            'stream': {
              'url': 'http://127.0.0.1:${host.port}/song',
              'container': 'm4a',
            },
          };
        },
        cancel: (_) async {},
        isOffline: () async => offline,
        isIOS: false,
      );
      disconnect = songs.connect(
        () async => (
          settings: const AppSettings(defaultService: 'example-a'),
          extensions: ExtensionState(
            extensions: [_extension('example-a')],
            isInitialized: true,
          ),
        ),
      );
      songs.choose = (_) => (quality: quality, provider: null);
      gateway = RelayStreamGateway(songs: songs, copies: copies);
    });

    tearDown(() async {
      disconnect();
      client.close(force: true);
      await gateway.dispose();
      await host.close(force: true);
    });

    Future<(int, List<int>)> read(String url, [String? range]) async {
      final request = await client.getUrl(Uri.parse(url));
      if (range != null) request.headers.set('range', range);
      final response = await request.close();
      return (
        response.statusCode,
        await response.fold(<int>[], (all, part) => all..addAll(part)),
      );
    }

    // The engine has the last bytes a moment before the copy does.
    Future<void> kept(String id) async {
      for (var i = 0; i < 200 && !copies.holds(_song(id).source); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(copies.holds(_song(id).source), isTrue);
    }

    test('reads a song played before from its copy', () async {
      final first = await gateway.open(_song('one'));
      expect((await read(first)).$2, _bytes);
      await kept('one');
      // Going back in the same song asks its host for nothing more.
      final part = await read(first, 'bytes=100-199');
      expect(part.$1, 206);
      expect(part.$2, _bytes.sublist(100, 200));
      await gateway.close(first);
      expect((asked, served), (1, 1));

      final again = await gateway.open(_song('one'));
      expect(again, isNot(first));
      expect(gateway.songAt(again)!.providerName, 'Example A');
      expect((await read(again)).$2, _bytes);
      final end = await read(again, 'bytes=-10');
      expect(end.$1, 206);
      expect(end.$2, _bytes.sublist(_bytes.length - 10));
      expect((await read(again, 'bytes=${_bytes.length}-')).$1, 416);
      expect((asked, served), (1, 1));

      gateway.prepareAhead([_song('one'), _song('two')]);
      for (var i = 0; i < 100 && asked < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(asked, 2, reason: 'only the song without a copy');
    });

    test('loads the next songs whole, as many as wanted', () async {
      copies.ahead = 2;
      gateway.prepareAhead([_song('one'), _song('two'), _song('three')]);
      await kept('one');
      await kept('two');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(copies.holds(_song('three').source), isFalse);
      expect((asked, served), (3, 2));
      offline = true;
      expect((await read(await gateway.open(_song('two')))).$2, _bytes);
      expect(served, 2);
    });

    test('loads none ahead while data is saved', () async {
      copies.ahead = 2;
      quality = 'low';
      gateway.prepareAhead([_song('one')]);
      for (var i = 0; i < 100 && asked < 1; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect((asked, served), (1, 0));
    });

    test('goes on from what was loaded of a song', () async {
      copies.ahead = 1;
      stall = 80000;
      gateway.prepareAhead([_song('one')]);
      var loaded = 0;
      for (var i = 0; i < 200 && loaded < stall!; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        loaded = [
          for (final file in files()) File(file).lengthSync(),
        ].fold(0, (sum, size) => sum + size);
      }
      expect(loaded, 80000);

      final url = await gateway.open(_song('one'));
      final part = await read(url, 'bytes=1000-1999');
      expect(part.$1, 206);
      expect(part.$2, _bytes.sublist(1000, 2000));
      expect(served, 1, reason: 'the host is not asked again for it');
      expect((await read(url)).$2, _bytes);
      expect(ranges.last, 'bytes=80000-199999');
      await kept('one');
      expect((asked, served), (1, 2));
    });

    test('drops a half loaded song that is not next any more', () async {
      copies.ahead = 1;
      stall = 80000;
      gateway.prepareAhead([_song('one')]);
      for (var i = 0; i < 200 && files().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(files(), hasLength(1));
      stall = null;
      gateway.prepareAhead([_song('two')]);
      await kept('two');
      expect(files(), hasLength(1));
      expect(copies.holds(_song('one').source), isFalse);
    });

    test('plays any copy offline, and fails for other songs', () async {
      await keep(_song('one').source, quality: 'low');
      offline = true;
      final url = await gateway.open(_song('one'));
      expect((await read(url)).$2, _bytes.sublist(0, 1000));
      await expectLater(
        gateway.open(_song('two')),
        throwsA(isA<SongStreamException>()),
      );
    });

    test('streams again when a copy does not play or is gone', () async {
      await keep(_song('one').source);
      final copy = await gateway.open(_song('one'));
      gateway.reject(copy);
      final fresh = await gateway.open(_song('one'));
      expect(asked, 1);
      expect((await read(fresh)).$2, _bytes);
      await kept('one');
      await gateway.close(fresh);

      final again = await gateway.open(_song('one'));
      expect(asked, 1);
      for (final file in files()) {
        File(file).deleteSync();
      }
      expect((await read(again)).$1, 404);
      expect((await read(await gateway.open(_song('one')))).$2, _bytes);
      expect(served, 2);
    });
  });
}
