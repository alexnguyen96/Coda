import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/services/service_library/wire_message.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/utils/request_pace.dart';

Uint8List _bytes(void Function(WireWriter message) write) {
  final writer = WireWriter();
  write(writer);
  return writer.take();
}

List<int> _gid(int number) => List.filled(16, 0)..[15] = number;
final _uri = 'spotify:track:${spotifyId(_gid(7))}';
String _hex(int byte, int length) =>
    byte.toRadixString(16).padLeft(2, '0') * length;

/// A song at Spotify: its own files, those of others that stand in for it,
/// and those only told when asked for.
class _Song {
  _Song({
    this.files = const {},
    this.others = const [],
    this.listed = const {},
  });

  /// The first byte of each file by its format.
  final Map<int, int> files;
  final List<(int, Map<int, int>)> others;
  final Map<int, int> listed;

  static void _file(WireWriter message, int format, int byte) => message
    ..bytes(1, List.filled(20, byte))
    ..number(2, format);

  static void _version(WireWriter message, int number, Map<int, int> files) {
    message
      ..bytes(1, _gid(number))
      ..text(2, 'Song')
      ..message(3, (album) => album.text(2, 'Blue'))
      ..message(4, (artist) => artist.text(2, 'Ann'))
      ..number(7, 200000 * 2);
    files.forEach(
      (format, byte) =>
          message.message(12, (file) => _file(file, format, byte)),
    );
  }

  Uint8List get track => _bytes((message) {
    _version(message, 7, files);
    for (final (number, files) in others) {
      message.message(13, (other) => _version(other, number, files));
    }
  });

  Uint8List get audio => _bytes((message) {
    listed.forEach(
      (format, byte) => message.message(
        1,
        (entry) => entry.message(1, (file) => _file(file, format, byte)),
      ),
    );
  });
}

void main() {
  late _Song song;
  late List<String> paths;
  late List<Map<String, dynamic>> opened;
  late List<Object> answers;
  late int renewals;
  var restricted = <String>{};
  var searches = true;
  Object? problem;
  late SpotifySongs songs;

  http.Response answer(http.Request request) {
    final path = request.url.path;
    switch (request.url.host) {
      case 'clienttoken.spotify.com':
        return http.Response('', 400);
      case 'accounts.spotify.com':
        renewals++;
        return http.Response(
          jsonEncode({'access_token': 'next$renewals', 'expires_in': 3600}),
          200,
        );
    }
    paths.add(path);
    if (path == '/extended-metadata/v0/extended-metadata') {
      final asked = WireMessage.parse(request.bodyBytes).message(2);
      final kind = asked.message(2).number(1);
      return http.Response.bytes(
        _bytes(
          (answer) => answer.message(2, (list) {
            list
              ..number(2, kind)
              ..message(3, (entity) {
                entity
                  ..text(2, asked.text(1))
                  ..message(
                    3,
                    (any) => any.bytes(2, kind == 10 ? song.track : song.audio),
                  );
              });
          }),
        ),
        200,
      );
    }
    if (path.startsWith('/context-resolve/')) {
      return http.Response(
        jsonEncode({
          'pages': [
            {
              'tracks': [
                if (searches) {'uri': _uri},
              ],
            },
          ],
        }),
        200,
      );
    }
    final file = path.split('/').last;
    return http.Response.bytes(
      _bytes((message) {
        if (restricted.contains(file)) {
          message.number(1, 3);
        } else {
          message
            ..text(2, 'https://a.example.invalid/$file')
            ..text(2, 'https://b.example.invalid/$file');
        }
      }),
      200,
    );
  }

  setUp(() {
    song = _Song(files: const {0: 0x10, 1: 0x11, 2: 0x12, 4: 0x14});
    paths = [];
    opened = [];
    answers = [];
    renewals = 0;
    restricted = {};
    searches = true;
    problem = null;
    final pass = SpotifyPass(
      SpotifySession(
        clientId: spotifyDesktopApp,
        access: 'access',
        refresh: 'refresh',
        expires: DateTime.now().add(const Duration(hours: 1)),
        user: 'ann',
        device: 'device',
      ),
      onSession: (_) async {},
    );
    songs = SpotifySongs(
      samples: true,
      talk: <T>(use) async {
        if (problem case final Object problem?) throw problem;
        final client = SpotifyLibraryClient(
          pass,
          web: ServiceHttp(
            pace: RequestPace(Duration.zero),
            wait: (_) async {},
            client: MockClient((request) async => answer(request)),
          ),
        );
        return use(client);
      },
      run: (request, _) async {
        opened.add(request);
        final next = answers.isEmpty ? 'open' : answers.removeAt(0);
        if (next is Exception) throw next;
        return {
          'status': next,
          'message': 'Because',
          'url': 'http://127.0.0.1:1/token/song.wav',
          'container': 'wav',
          'bytes': 1000,
        };
      },
    );
  });

  PlayableMedia media({
    String? id,
    String? page,
    int seconds = 200,
    String name = 'Song',
  }) => PlayableMedia.streamedFromTrack(
    Track(
      id: id ?? _uri,
      source: 'example-a',
      name: name,
      artistName: 'Ann',
      albumName: 'Blue',
      duration: seconds,
      externalUrl: page,
    ),
  );

  Future<SongStream> open(PlayableMedia media, {String quality = ''}) =>
      songs.open(media, quality: quality, requestId: 'request');
  Matcher failsWith(SongStreamFailure failure) => throwsA(
    isA<SongStreamException>()
        .having((e) => e.failure, 'failure', failure)
        .having((e) => e.provider, 'provider', SpotifySongs.accountId),
  );

  test('a song of Spotify plays in the best quality', () async {
    final stream = await open(media());
    expect(opened.single, {
      'operation': 'account_songs_open',
      'service': 'spotify',
      'access': 'access',
      'device': 'device',
      'track': '${_hex(0, 15)}07',
      'file': _hex(0x12, 20),
      'addresses': [
        'https://a.example.invalid/${_hex(0x12, 20)}',
        'https://b.example.invalid/${_hex(0x12, 20)}',
      ],
      'samples': true,
    });
    expect(stream.url.host, '127.0.0.1');
    expect((stream.container, stream.codec), ('wav', 'vorbis'));
    expect((stream.bitrate, stream.qualityLabel), (320000, '320 kbps'));
    expect(stream.duration, const Duration(seconds: 200));
    expect((stream.provider, stream.trackId), (SpotifySongs.accountId, _uri));
    expect(stream.playsOnly, isTrue);
  });

  test('a lower quality is asked for by the names of extensions', () async {
    expect((await open(media(), quality: 'high')).bitrate, 160000);
    expect((await open(media(), quality: 'low')).bitrate, 96000);
    song = _Song(files: const {0: 0x10});
    expect((await open(media())).bitrate, 96000);
  });

  test('songs of elsewhere are found by name and length', () async {
    expect((await open(media(id: 'x1', seconds: 203))).trackId, _uri);
    await expectLater(
      open(media(id: 'x2', seconds: 260)),
      failsWith(SongStreamFailure.notFound),
    );
    await expectLater(
      open(media(id: 'x3', name: 'Another')),
      failsWith(SongStreamFailure.notFound),
    );
    // One that was found is not searched for again.
    searches = false;
    expect((await open(media(id: 'x1', seconds: 203))).trackId, _uri);
    await expectLater(
      open(media(id: 'x4')),
      failsWith(SongStreamFailure.notFound),
    );
  });

  test('a page of Spotify tells the song without a search', () async {
    final id = _uri.split(':').last;
    for (final song in [
      media(id: 'spotify:$id'),
      media(id: 'y', page: 'https://open.spotify.com/track/$id?si=1'),
      media(id: 'z', page: 'https://open.spotify.com/intl-de/track/$id'),
    ]) {
      expect((await open(song)).trackId, _uri);
    }
    expect(paths.where((path) => path.startsWith('/context')), isEmpty);
  });

  test('another version stands in for one that is kept back', () async {
    song = _Song(
      files: const {2: 0x21},
      others: const [
        (8, {2: 0x22}),
        (9, {2: 0x23}),
      ],
    );
    restricted = {_hex(0x21, 20)};
    answers = ['refused'];
    await open(media());
    expect(
      [for (final request in opened) (request['track'], request['file'])],
      [
        ('${_hex(0, 15)}08', _hex(0x22, 20)),
        ('${_hex(0, 15)}09', _hex(0x23, 20)),
      ],
    );
    answers = ['refused', 'refused'];
    await expectLater(open(media()), failsWith(SongStreamFailure.notFound));
  });

  test('files a song does not name are asked for', () async {
    song = _Song(listed: const {1: 0x31, 16: 0x32});
    expect((await open(media())).bitrate, 160000);
    expect(opened.single['file'], _hex(0x31, 20));
    song = _Song();
    await expectLater(open(media()), failsWith(SongStreamFailure.notFound));
  });

  test('a token that ran out is renewed once', () async {
    answers = ['sign_in'];
    await open(media());
    expect(opened.last['access'], 'next1');
    expect(songs.problem.value, isNull);

    answers = ['sign_in', 'sign_in'];
    await expectLater(open(media()), failsWith(SongStreamFailure.signIn));
    expect(songs.problem.value, SpotifySongsProblem.signIn);
    await open(media());
    expect(songs.problem.value, isNull);
  });

  test('an account that pays nothing is told apart', () async {
    answers = ['premium'];
    await expectLater(open(media()), failsWith(SongStreamFailure.other));
    expect(songs.problem.value, SpotifySongsProblem.premium);
    await songs.signOut();
    expect(songs.problem.value, isNull);
    expect(opened.last, {
      'operation': 'account_songs_sign_out',
      'service': 'spotify',
    });
  });

  test('trouble is told as what it is', () async {
    for (final (trouble, failure) in [
      ('rate_limited', SongStreamFailure.rateLimited),
      ('expired', SongStreamFailure.other),
      ('unavailable', SongStreamFailure.other),
      (
        PlatformException(code: 'CANCELLED', message: 'Request cancelled'),
        SongStreamFailure.cancelled,
      ),
    ]) {
      answers = [trouble];
      await expectLater(open(media()), failsWith(failure));
    }
    problem = const ServiceException(ServiceProblem.offline);
    await expectLater(open(media()), failsWith(SongStreamFailure.offline));
    expect(songs.problem.value, isNull);
    problem = const ServiceException(ServiceProblem.signedOut);
    await expectLater(open(media()), failsWith(SongStreamFailure.signIn));
    expect(songs.problem.value, SpotifySongsProblem.signIn);
  });

  test('a song given up is not opened', () async {
    final gone = expectLater(
      open(media()),
      failsWith(SongStreamFailure.cancelled),
    );
    await songs.cancel('request');
    await gone;
    expect(opened, isEmpty);
  });
}
