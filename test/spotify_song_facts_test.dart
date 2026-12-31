import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/service_library/wire_message.dart';
import 'package:mornye/services/song_credits.dart';
import 'package:mornye/services/wanted_song.dart';
import 'package:mornye/utils/request_pace.dart';
import 'package:mornye/utils/stream_source.dart';

Uint8List _bytes(void Function(WireWriter message) write) {
  final writer = WireWriter();
  write(writer);
  return writer.take();
}

List<int> _gid(int number) => List.filled(16, 0)..[15] = number;
final _id = spotifyId(_gid(7))!;
final _uri = 'spotify:track:$_id';

const WantedSong _song = (
  title: 'Song',
  artist: 'Ann',
  isrc: '',
  seconds: 200,
  source: '',
);

void main() {
  late List<String> paths;
  late Map<String, Object?> pages;
  var length = 200;
  late SpotifyLibraryClient client;
  late SpotifySongLookup lookup;

  /// The answer about a song.
  Uint8List about(int kind, String uri) => _bytes(
    (answer) => answer.message(2, (list) {
      list
        ..number(2, kind)
        ..message(3, (entity) {
          entity
            ..message(1, (head) => head.number(1, 200))
            ..text(2, uri);
          final song = _bytes(
            (song) => song
              ..bytes(1, _gid(7))
              ..text(2, 'Song')
              ..message(4, (artist) => artist.text(2, 'Ann'))
              ..number(7, length * 1000 * 2),
          );
          entity.message(3, (any) => any.bytes(2, song));
        });
    }),
  );

  setUp(() {
    paths = [];
    pages = {};
    length = 200;
    client = SpotifyLibraryClient(
      SpotifyPass(
        SpotifySession(
          clientId: spotifyDesktopApp,
          access: 'access',
          refresh: 'refresh',
          expires: DateTime.now().add(const Duration(hours: 1)),
          user: 'ann',
          device: 'device',
        ),
        onSession: (_) async {},
      ),
      web: ServiceHttp(
        pace: RequestPace(Duration.zero),
        wait: (_) async {},
        client: MockClient((request) async {
          final path = request.url.path;
          if (request.url.host == 'clienttoken.spotify.com') {
            return http.Response('', 400);
          }
          expect(request.headers['authorization'], 'Bearer access');
          paths.add(path);
          if (path == '/extended-metadata/v0/extended-metadata') {
            final asked = WireMessage.parse(request.bodyBytes).message(2);
            return http.Response.bytes(
              about(asked.message(2).number(1), asked.text(1)),
              200,
            );
          }
          if (path.startsWith('/context-resolve/')) {
            return http.Response(
              jsonEncode({
                'pages': [
                  {
                    'tracks': [
                      {'uri': _uri},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          final page = pages[path];
          return page == null
              ? http.Response('', 404)
              : http.Response.bytes(utf8.encode(jsonEncode(page)), 200);
        }),
      ),
    );
    lookup = SpotifySongLookup(<T>(use) => use(client));
  });

  test('a song of another service is found once by its name', () async {
    Future<String?> find(WantedSong song) =>
        lookup.about(song, (_, uri) async => uri);
    expect(await find(_song), _uri);
    expect(await find(_song), _uri);
    expect(
      paths.where((path) => path.startsWith('/context-resolve/')),
      hasLength(1),
    );
    paths.clear();
    // One of Spotify's own needs no search.
    expect(
      await find((
        title: 'Song',
        artist: 'Ann',
        isrc: '',
        seconds: 0,
        source: streamSource(extensionId: 'example-a', trackId: _uri),
      )),
      _uri,
    );
    expect(paths, isEmpty);
    length = 320;
    expect(
      await find((
        title: 'Song',
        artist: 'Ann',
        isrc: '',
        seconds: 240,
        source: 'other',
      )),
      isNull,
    );
  });

  test('the people behind a song come with what they did', () async {
    pages['/track-credits-view/v0/experimental/$_id/credits'] = {
      'trackTitle': 'Song',
      'roleCredits': [
        {
          'roleTitle': 'Performers',
          'artists': [
            {
              'name': 'Ann',
              'subroles': ['main artist'],
            },
            {'name': ' '},
          ],
        },
        {
          'roleTitle': 'Writers',
          'artists': [
            {
              'name': 'Bo',
              'subroles': ['composer', 'lyricist'],
            },
          ],
        },
        {'roleTitle': 'Producers', 'artists': <Object?>[]},
        {
          'roleTitle': 'Engineers',
          'artists': [
            {'name': 'Cy'},
          ],
        },
      ],
    };
    final credits = await client.creditsOf(_uri);
    expect(
      {
        for (final MapEntry(:key, :value) in credits.entries)
          key: [for (final person in value) (person.name, person.roles.length)],
      },
      {
        CreditGroup.performed: [('Ann', 1)],
        CreditGroup.written: [('Bo', 2)],
        CreditGroup.sound: [('Cy', 0)],
      },
    );
    pages.clear();
    expect(await client.creditsOf(_uri), isEmpty);
  });
}
