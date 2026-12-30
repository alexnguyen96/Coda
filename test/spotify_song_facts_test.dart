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
  Uint8List? canvas;
  var length = 200;
  late SpotifyLibraryClient client;
  late SpotifySongLookup lookup;

  /// The answer about a song: kind 10 is the song itself, 1 its canvas.
  Uint8List about(int kind, String uri) => _bytes(
    (answer) => answer.message(2, (list) {
      list
        ..number(2, kind)
        ..message(3, (entity) {
          entity
            ..message(1, (head) => head.number(1, 200))
            ..text(2, uri);
          final value = kind == 1
              ? canvas
              : _bytes(
                  (song) => song
                    ..bytes(1, _gid(7))
                    ..text(2, 'Song')
                    ..message(4, (artist) => artist.text(2, 'Ann'))
                    ..number(7, length * 1000 * 2),
                );
          if (value != null) {
            entity.message(3, (any) => any.bytes(2, value));
          }
        });
    }),
  );

  setUp(() {
    paths = [];
    pages = {};
    canvas = null;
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

  Uint8List canvasOf(String address, int type) => _bytes(
    (message) => message
      ..text(1, 'id')
      ..text(2, address)
      ..number(4, type),
  );

  test('a song has the canvas that moves', () async {
    const address = 'https://canvas.example.invalid/a.mp4';
    for (final (value, expected) in [
      (canvasOf(address, 2), Uri.parse(address)),
      (canvasOf(address, 1), Uri.parse(address)),
      // A still, a GIF, and an address in the open.
      (canvasOf(address, 0), null),
      (canvasOf(address, 4), null),
      (canvasOf('http://canvas.example.invalid/a.mp4', 2), null),
      (null, null),
    ]) {
      canvas = value;
      expect(await client.canvasOf(_uri), expected);
    }
  });

  test('a song of another service is found once by its name', () async {
    canvas = canvasOf('https://canvas.example.invalid/a.mp4', 2);
    Future<Uri?> find(WantedSong song) =>
        lookup.about(song, (client, uri) => client.canvasOf(uri));
    expect(await find(_song), isNotNull);
    expect(await find(_song), isNotNull);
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
      isNotNull,
    );
    expect(paths, ['/extended-metadata/v0/extended-metadata']);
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

  test('friends come with their last song, the newest first', () async {
    Map<String, Object?> friend(String id, int at, {String? name}) => {
      'timestamp': at,
      'user': {
        'uri': 'spotify:user:$id',
        'name': ?name,
        'imageUrl': 'http://pictures.example.invalid/$id',
      },
      'track': {
        'uri': _uri,
        'name': 'Song',
        'imageUrl': 'http://covers.example.invalid/a',
        'album': {'uri': 'spotify:album:a', 'name': 'Blue'},
        'artist': {'uri': 'spotify:artist:a', 'name': 'Ann'},
        'context': {'uri': 'spotify:playlist:a', 'name': 'Mix', 'index': 0},
      },
    };
    pages['/presence-view/v1/buddylist'] = {
      'friends': [
        friend('bo%20b', 1000),
        friend('cy', 5000, name: 'Cy'),
        {
          'user': {'uri': 'spotify:user:quiet', 'name': 'Quiet'},
        },
      ],
    };
    final friends = await client.friends();
    expect(friends.map((friend) => friend.name), ['Cy', 'bo b']);
    final cy = friends.first;
    expect(cy.song.id, _uri);
    expect((cy.song.name, cy.song.artistName, cy.from), ('Song', 'Ann', 'Mix'));
    expect(cy.song.coverUrl, 'https://covers.example.invalid/a');
    expect(cy.picture, 'https://pictures.example.invalid/cy');
    expect(cy.isPlaying(cy.at.add(const Duration(minutes: 14))), isTrue);
    expect(cy.isPlaying(cy.at.add(const Duration(minutes: 15))), isFalse);
    pages['/presence-view/v1/buddylist'] = {'friends': <Object?>[]};
    expect(await client.friends(), isEmpty);
  });
}
