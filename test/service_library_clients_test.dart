import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/apple_music_client.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/utils/request_pace.dart';

typedef _Answer = Object? Function(http.Request request);

/// Answers with what [answer] gives: a map as JSON, a text as it is, a
/// number as a bare status.
ServiceHttp _web(_Answer answer, [List<http.Request>? log]) => ServiceHttp(
  pace: RequestPace(Duration.zero),
  wait: (_) async {},
  client: MockClient((request) async {
    log?.add(request);
    return switch (answer(request)) {
      final http.Response response => response,
      final int status => http.Response('', status),
      final String text => http.Response(text, 200),
      final Object json => http.Response.bytes(
        utf8.encode(jsonEncode(json)),
        200,
      ),
      null => http.Response('', 404),
    };
  }),
);

String _token({String issuer = 'AMPWebPlay', int end = 4102444800}) {
  String part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'ES256'})}.${part({'iss': issuer, 'exp': end})}.sig-1';
}

const _song = Track(
  id: 'x',
  name: 'Blue',
  artistName: 'Ann',
  albumName: '',
  duration: 1,
);

/// All rows of a list that comes in parts.
Future<List<T>> _all<T>(Stream<ServicePart<T>> parts) async => [
  await for (final part in parts) ...part.rows,
];

void main() {
  group('Spotify', () {
    SpotifySession session({DateTime? expires}) => SpotifySession(
      clientId: 'client',
      access: 'old',
      refresh: 'refresh',
      expires: expires ?? DateTime.now().add(const Duration(hours: 1)),
    );

    SpotifyClient client(
      _Answer answer, {
      SpotifySession? as,
      List<http.Request>? log,
      List<SpotifySession>? kept,
    }) => SpotifyClient(
      SpotifyPass(
        as ?? session(),
        onSession: (session) async => kept?.add(session),
      ),
      web: _web(answer, log),
    );

    Map<String, Object?> track(String id) => {
      'id': id,
      'type': 'track',
      'name': 'Song $id',
      'duration_ms': 61500,
      'artists': [
        {'name': 'Ann'},
        {'name': 'Bob'},
      ],
      'external_ids': {'isrc': 'USABC1234567'},
      'album': {
        'name': 'Blue',
        'images': [
          {'url': 'https://i.scdn.co/small', 'width': 64},
          {'url': 'https://i.scdn.co/large', 'width': 640},
        ],
      },
    };

    test('reads every page of a playlist and leaves out episodes', () async {
      final spotify = client(
        (request) => switch (request.url.queryParameters['offset']) {
          null => {
            'items': [
              {'item': track('1')},
              {
                'item': {'id': 'e', 'type': 'episode', 'name': 'Talk'},
              },
              {'item': null},
            ],
            'next': 'https://api.spotify.com/v1/playlists/p/items?offset=100',
          },
          // The name of the field before 2026.
          _ => {
            'items': [
              {'track': track('2')},
            ],
            'next': null,
          },
        },
      );
      final songs = await spotify.playlistTracks(
        const ServicePlaylist(id: 'p', name: 'P'),
      );
      expect(songs!.map((song) => song.id), [
        'spotify:track:1',
        'spotify:track:2',
      ]);
      expect(songs.first.artistName, 'Ann, Bob');
      expect(songs.first.coverUrl, 'https://i.scdn.co/large');
      expect(songs.first.isrc, 'USABC1234567');
      expect(songs.first.duration, 62);
    });

    test('lists the liked songs as a playlist before the others', () async {
      final spotify = client(
        (request) => switch (request.url.path) {
          '/v1/me/tracks' => {
            'total': 7,
            'items': [
              {'added_at': '2026-01-01'},
            ],
          },
          _ => {
            'items': [
              null,
              {
                'id': 'p',
                'name': 'Road',
                'snapshot_id': 's1',
                'owner': {'display_name': 'Ann'},
                'items': {'total': 3},
              },
            ],
          },
        },
      );
      final playlists = await spotify.playlists();
      expect(playlists.map((row) => row.id), [SpotifyClient.likedId, 'p']);
      expect(playlists.last.count, 3);
      expect(playlists.last.revision, 's1');
      expect(playlists.last.owner, 'Ann');
    });

    test('tells when an album was saved', () async {
      final spotify = client(
        (request) => switch (request.url.path) {
          '/v1/me/albums' => {
            'items': [
              {
                'added_at': '2026-03-04T05:06:07Z',
                'album': {
                  'id': 'a',
                  'name': 'Blue',
                  'artists': [
                    {'name': 'Ann'},
                  ],
                  'release_date': '2014-10-27',
                  'tracks': {'items': <Object>[], 'next': null},
                },
              },
            ],
          },
          _ => null,
        },
      );
      final album = (await _all(spotify.albums())).single;
      expect(album.id, 'spotify:album:a');
      expect(album.year, '2014');
      expect(album.added, DateTime.utc(2026, 3, 4, 5, 6, 7));
    });

    test('a playlist whose songs are kept back is no failure', () async {
      final spotify = client((_) => 403);
      expect(
        await spotify.playlistTracks(const ServicePlaylist(id: 'p', name: 'P')),
        isNull,
      );
    });

    test('renews a session that has run out and keeps the new one', () async {
      final kept = <SpotifySession>[];
      final log = <http.Request>[];
      final spotify = client(
        (request) => request.url.host == 'accounts.spotify.com'
            ? {'access_token': 'new', 'expires_in': 3600}
            : {'display_name': 'Ann'},
        as: session(expires: DateTime.now()),
        kept: kept,
        log: log,
      );
      expect(await spotify.account(), 'Ann');
      expect(kept.single.access, 'new');
      expect(kept.single.refresh, 'refresh');
      expect(log.last.headers['authorization'], 'Bearer new');
    });

    test('says that it is signed out when the renewal is refused', () async {
      final spotify = client(
        (request) => request.url.host == 'accounts.spotify.com' ? 400 : 401,
      );
      await expectLater(
        spotify.account(),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.problem,
            'problem',
            ServiceProblem.signedOut,
          ),
        ),
      );
    });

    test('never takes the token to another host', () async {
      final log = <http.Request>[];
      final spotify = client(
        (_) => {'items': <Object>[], 'next': 'https://example.com/v1/more'},
        log: log,
      );
      await expectLater(
        spotify.playlistTracks(const ServicePlaylist(id: 'p', name: 'P')),
        throwsA(isA<ServiceException>()),
      );
      expect(log.map((request) => request.url.host).toSet(), {
        'api.spotify.com',
      });
    });

    test('finds a song by its code, else by its names', () async {
      final spotify = client((request) {
        final query = request.url.queryParameters['q']!;
        return {
          'tracks': {
            'items': [
              if (query.startsWith('isrc:'))
                {'uri': 'spotify:track:code'}
              else ...[
                {
                  'uri': 'spotify:track:cover',
                  'name': 'Blue',
                  'artists': [
                    {'name': 'Tribute Band'},
                  ],
                },
                {
                  'uri': 'spotify:track:names',
                  'name': 'Blue - Remastered 2011',
                  'artists': [
                    {'name': 'Ann'},
                  ],
                },
              ],
            ],
          },
        };
      });
      expect(
        await spotify.find([
          _song.copyWith(isrc: 'USABC1234567'),
          _song,
          _song.copyWith(name: 'Red'),
          _song.copyWith(id: 'spotify:track:own'),
        ]),
        [
          'spotify:track:code',
          'spotify:track:names',
          null,
          'spotify:track:own',
        ],
      );
    });

    test('fills a new private playlist in parts of a hundred', () async {
      final log = <http.Request>[];
      final spotify = client((_) => {'id': 'new'}, log: log);
      await spotify.createPlaylist('Mix', [
        for (var i = 0; i < 230; i++) 'spotify:track:$i',
      ]);
      expect(jsonDecode(log.first.body), {'name': 'Mix', 'public': false});
      expect(
        [
          for (final request in log.skip(1))
            ((jsonDecode(request.body) as Map)['uris'] as List).length,
        ],
        [100, 100, 30],
      );
    });

    test('adds songs, albums and artists alike', () async {
      final log = <http.Request>[];
      final spotify = client((_) => 200, log: log);
      await spotify.writer.addFavorites([
        for (var i = 0; i < 50; i++) 'spotify:track:$i',
      ]);
      expect(log.map((request) => request.method), ['PUT', 'PUT']);
      expect(log.first.url.path, '/v1/me/library');
      expect(
        log.map(
          (request) => request.url.queryParameters['uris']!.split(',').length,
        ),
        [40, 10],
      );
      await spotify.writer.addArtists(['spotify:artist:1']);
      expect(log.last.url.queryParameters, {'uris': 'spotify:artist:1'});
    });

    test('changes single songs and playlists', () async {
      final log = <http.Request>[];
      final spotify = client(
        (request) =>
            request.url.path.endsWith('/contains') ? const [true] : 200,
        log: log,
      );
      final editor = spotify.editor;
      final standing = await editor.standing('spotify:track:1');
      expect(standing.rating, SongRating.liked);
      expect(standing.places, isNull);
      await editor.rate('spotify:track:1', SongRating.none);
      await editor.rate('spotify:track:1', SongRating.liked);
      await editor.takeOut('road', 'spotify:track:1');
      await editor.renamePlaylist('road', 'Rain');
      await editor.deletePlaylist('road');
      expect(
        [
          for (final request in log)
            '${request.method} ${request.url.path} '
                '${request.url.queryParameters['uris'] ?? request.body}',
        ],
        [
          'GET /v1/me/library/contains spotify:track:1',
          'DELETE /v1/me/library spotify:track:1',
          'PUT /v1/me/library spotify:track:1',
          'DELETE /v1/playlists/road/items '
              '{"items":[{"uri":"spotify:track:1"}]}',
          'PUT /v1/playlists/road {"name":"Rain"}',
          'DELETE /v1/me/library spotify:playlist:road',
        ],
      );
    });

    test('a sign-in without the right to add is refused', () async {
      final spotify = client((_) => 403);
      await expectLater(
        spotify.writer.addAlbums(['spotify:album:1']),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.problem,
            'problem',
            ServiceProblem.refused,
          ),
        ),
      );
    });

    test('finds albums and artists by their names', () async {
      final spotify = client(
        (request) => switch (request.url.queryParameters['type']) {
          'album' => {
            'albums': {
              'items': [
                {
                  'id': 'tribute',
                  'name': 'Blue',
                  'artists': [
                    {'name': 'Tribute Band'},
                  ],
                },
                {
                  'id': 'own',
                  'name': 'Blue',
                  'total_tracks': 9,
                  'artists': [
                    {'name': 'Ann'},
                  ],
                },
              ],
            },
          },
          _ => {
            'artists': {
              'items': [
                {'id': 'fan', 'name': 'Ann Fan'},
                {'id': 'ann', 'name': 'ANN'},
              ],
            },
          },
        },
      );
      const album = ServiceAlbum(id: 'x', name: 'Blue', artist: 'Ann');
      expect((await spotify.writer.findAlbum(album))?.id, 'spotify:album:own');
      expect(await spotify.writer.findArtist('Ann'), 'spotify:artist:ann');
    });

    test('tells which playlists the person may add to', () async {
      Map<String, Object?> list(String id, String owner) => {
        'id': id,
        'name': id,
        'owner': {'id': owner, 'display_name': 'Same Name'},
      };
      final spotify = client(
        (request) => switch (request.url.path) {
          '/v1/me/tracks' => {'total': 0, 'items': <Object>[]},
          '/v1/me' => {'id': 'ann'},
          _ => {
            'items': [
              list('own', 'ann'),
              list('theirs', 'bob'),
              {...list('shared', 'bob'), 'collaborative': true},
            ],
          },
        },
      );
      expect(
        {for (final list in await spotify.playlists()) list.id: list.editable},
        {'own': true, 'theirs': false, 'shared': true},
      );
    });
  });

  group('Apple Music', () {
    const user = 'AuserToken+with/letters=and0123456789and0123456789';
    final app = _token();

    AppleMusicClient client(
      _Answer answer, {
      String? kept,
      List<http.Request>? log,
      List<AppleMusicSession>? sessions,
    }) => AppleMusicClient(
      session: AppleMusicSession(user: user, app: kept),
      onSession: (session) async => sessions?.add(session),
      web: _web(
        (request) => switch (request.url.path) {
          '/us/search' =>
            '<script src="/assets/index~abc-12.js"></script>'
                '<script src="/assets/index-legacy~x.js"></script>',
          '/assets/index~abc-12.js' =>
            'a="${_token(issuer: 'Other')}",b="${_token(end: 1)}",c="$app"',
          '/v1/me/storefront' => {
            'data': [
              {'id': 'de'},
            ],
          },
          _ => answer(request),
        },
        log,
      ),
    );

    test('the token is found in whatever was copied', () {
      for (final pasted in [
        user,
        '  "$user"\n',
        'media-user-token=$user',
        'geo=DE; media-user-token=$user; itua=DE',
        'media-user-token\t$user\t.music.apple.com\t/',
        'media-user-token=${Uri.encodeComponent(user)}; path=/',
        '"media-user-token": "$user",',
      ]) {
        expect(readMediaUserToken(pasted), user, reason: pasted);
      }
      for (final wrong in ['', 'hello', 'https://music.apple.com/', '%zz']) {
        expect(readMediaUserToken(wrong), isNull, reason: wrong);
      }
    });

    test("reads the web player's token once and keeps it", () async {
      final log = <http.Request>[];
      final sessions = <AppleMusicSession>[];
      final apple = client((_) => null, log: log, sessions: sessions);
      expect(await apple.account(), 'Apple Music');
      await apple.playlists();
      expect(sessions.single.app, app);
      final pages = log.where((request) => request.url.path == '/us/search');
      expect(pages, hasLength(1));
      // The person's token goes to the library only.
      for (final request in log) {
        final library = request.url.host == 'amp-api.music.apple.com';
        expect(request.headers['media-user-token'], library ? user : isNull);
        expect(
          request.headers['authorization'],
          library ? 'Bearer $app' : isNull,
        );
      }
    });

    test('a kept token is used until it is refused', () async {
      final kept = _token(end: 4102444000);
      final log = <http.Request>[];
      final apple = client(
        (request) =>
            request.headers['authorization'] == 'Bearer $kept' ? 401 : null,
        kept: kept,
        log: log,
      );
      expect(await apple.playlists(), isEmpty);
      expect(
        [
          for (final request in log)
            if (request.url.host == 'amp-api.music.apple.com')
              request.headers['authorization'],
        ],
        ['Bearer $kept', 'Bearer $app'],
      );
    });

    test('says that it is signed out when the token has run out', () async {
      final apple = client((_) => 403, kept: app);
      await expectLater(
        apple.playlists(),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.problem,
            'problem',
            ServiceProblem.signedOut,
          ),
        ),
      );
    });

    Map<String, Object?> song(String id, {String? catalogId}) => {
      'id': id,
      'type': 'library-songs',
      'attributes': {
        'name': 'Song $id',
        'artistName': 'Ann',
        'albumName': 'Blue',
        'durationInMillis': 200400,
        'trackNumber': 2,
        'contentRating': 'explicit',
        'artwork': {
          'url': 'https://is1-ssl.mzstatic.com/a/{w}x{h}bb.jpg',
          'width': 3000,
          'height': 600,
        },
        'playParams': {'catalogId': ?catalogId},
      },
    };

    test('lists albums at once, and reads their songs later', () async {
      final log = <http.Request>[];
      final apple = client(
        (request) => switch (request.url.path) {
          '/v1/me/library/albums' => {
            'meta': {'total': 1},
            'data': [
              {
                'id': 'l.1',
                'attributes': {
                  'name': 'Blue',
                  'artistName': 'Ann',
                  'releaseDate': '2014-10-27',
                  'dateAdded': '2026-03-04T05:06:07Z',
                  'trackCount': 3,
                },
              },
            ],
          },
          '/v1/me/library/albums/l.1/tracks' => {
            'data': [
              if (request.url.queryParameters['offset'] == null) ...[
                song('i.1', catalogId: '11'),
                song('i.2'),
              ] else
                song('i.3', catalogId: '13'),
            ],
            if (request.url.queryParameters['offset'] == null)
              'next': '/v1/me/library/albums/l.1/tracks?offset=2',
          },
          '/v1/catalog/de/songs' => {
            'data': [
              {
                'id': '11',
                'attributes': {'isrc': 'USABC1234567'},
              },
            ],
          },
          _ => null,
        },
        kept: app,
        log: log,
      );
      final part = await apple.albums().single;
      expect(part.total, 1);
      final listed = part.rows.single;
      expect(listed.id, 'apple-music:album:l.1');
      expect(listed.year, '2014');
      expect(listed.added, DateTime.utc(2026, 3, 4, 5, 6, 7));
      expect(listed.tracks, isEmpty);
      expect(log, hasLength(1));
      expect(log.single.url.queryParameters, {'limit': '100'});

      final album = (await apple.withSongs([listed])).single;
      expect(album.id, listed.id);
      expect(album.tracks.map((song) => song.id), [
        'apple-music:11',
        'apple-music:i.2',
        'apple-music:13',
      ]);
      final first = album.tracks.first;
      expect(first.isrc, 'USABC1234567');
      expect(first.duration, 200);
      expect(first.explicit, isTrue);
      expect(first.albumArtist, 'Ann');
      expect(first.totalTracks, 3);
      expect(first.coverUrl, 'https://is1-ssl.mzstatic.com/a/1000x600bb.jpg');
      final codes = log.singleWhere(
        (request) => request.url.path == '/v1/catalog/de/songs',
      );
      expect(codes.url.queryParameters['ids'], '11,13');
    });

    test('the next page is asked as the first was', () async {
      final log = <http.Request>[];
      final apple = client(
        (request) => {
          'data': [
            {
              'id': 'r.${request.url.queryParameters['offset'] ?? 0}',
              'attributes': {'name': 'Ann'},
            },
          ],
          if (!request.url.queryParameters.containsKey('offset'))
            'next': '/v1/me/library/artists?offset=100',
        },
        kept: app,
        log: log,
      );
      expect(await _all(apple.artists()), hasLength(2));
      expect(log.last.url.queryParameters, {
        'limit': '100',
        'include': 'catalog',
        'offset': '100',
      });
    });

    test('only the playlists of the own tell when they changed', () async {
      Future<List<String?>> revisions(DateTime now) async {
        final apple = AppleMusicClient(
          session: AppleMusicSession(user: user, app: app),
          onSession: (_) async {},
          now: () => now,
          web: _web(
            (_) => {
              'data': [
                for (final (id, own) in [('p.1', true), ('p.2', false)])
                  {
                    'id': id,
                    'attributes': {
                      'name': id,
                      'canEdit': own,
                      'lastModifiedDate': '2026-03-04T05:06:07Z',
                    },
                  },
              ],
            },
          ),
        );
        return [for (final row in await apple.playlists()) row.revision];
      }

      final first = await revisions(DateTime.utc(2026, 12, 25));
      expect(first.first, startsWith('2026-03-04T05:06:07Z'));
      expect(first.last, isNull);
      expect(await revisions(DateTime.utc(2026, 12, 26)), first);
      // Once a week they are read anyway.
      expect(await revisions(DateTime.utc(2027, 1, 2)), isNot(first));
    });

    test('leaves out the favourite songs, not what is named so', () async {
      final log = <http.Request>[];
      Map<String, dynamic> row(
        String id, {
        bool? canDelete,
        List<String>? tags,
      }) => {
        'id': id,
        'attributes': {
          'name': 'Favourite Songs',
          'canDelete': ?canDelete,
          'tags': ?tags,
        },
      };
      final apple = client(
        (request) => request.url.queryParameters.containsKey('offset')
            ? {
                'data': [
                  row('p.made', canDelete: false, tags: ['favorited']),
                  row('p.liked', canDelete: true, tags: ['favorited']),
                  row('p.fixed', canDelete: false),
                ],
              }
            : {
                'data': [row('p.own', canDelete: true), row('p.bare')],
                'next': '/v1/me/library/playlists?offset=100',
              },
        kept: app,
        log: log,
      );
      expect(
        [for (final playlist in await apple.playlists()) playlist.id],
        ['p.own', 'p.bare', 'p.liked', 'p.fixed'],
      );
      // Apple gives the tags only to who asks, on every page.
      expect(log, hasLength(2));
      for (final request in log) {
        expect(request.url.queryParameters['extend'], 'tags');
      }
    });

    test('an empty playlist is empty, not kept back', () async {
      final apple = client((_) => 404, kept: app);
      expect(
        await apple.playlistTracks(const ServicePlaylist(id: 'p.1', name: 'P')),
        isEmpty,
      );
    });

    test('finds songs by code in one request, else by name', () async {
      final log = <http.Request>[];
      final apple = client(
        (request) => switch (request.url.path) {
          '/v1/catalog/de/songs' => {
            'data': [
              {
                'id': '1',
                'attributes': {'isrc': 'USABC1234567'},
              },
            ],
          },
          _ => {
            'results': {
              'songs': {
                'data': [
                  {
                    'id': '2',
                    'attributes': {
                      'name': 'Blue (Deluxe)',
                      'artistName': 'Ann & Bob',
                    },
                  },
                ],
              },
            },
          },
        },
        kept: app,
        log: log,
      );
      expect(
        await apple.find([
          _song.copyWith(isrc: 'USABC1234567'),
          _song.copyWith(isrc: 'usabc1234567'),
          _song,
          _song.copyWith(name: 'Red'),
          _song.copyWith(id: 'apple-music:99'),
        ]),
        ['1', '1', '2', null, '99'],
      );
      expect(
        log.where((request) => request.url.path == '/v1/catalog/de/songs'),
        hasLength(1),
      );
    });

    test('marks favorites and adds albums by their numbers', () async {
      final log = <http.Request>[];
      final apple = client((_) => http.Response('', 202), kept: app, log: log);
      await apple.writer.addFavorites([for (var i = 0; i < 60; i++) '$i']);
      await apple.writer.addAlbums(['7', '8']);
      await apple.writer.addArtists(['9']);
      expect(
        [
          for (final request in log)
            '${request.method} ${request.url.path} '
                '${request.url.queryParameters.keys.single} '
                '${request.url.queryParameters.values.single.split(',').length}',
        ],
        [
          'POST /v1/me/favorites ids[songs] 50',
          'POST /v1/me/favorites ids[songs] 10',
          'POST /v1/me/library ids[albums] 2',
          'POST /v1/me/favorites ids[artists] 1',
        ],
      );
    });

    test('rates songs, and says when there is no rating', () async {
      final log = <http.Request>[];
      Object? rated;
      final apple = client(
        (request) => request.method == 'GET' ? rated : http.Response('', 204),
        kept: app,
        log: log,
      );
      expect((await apple.editor.standing('7')).rating, SongRating.none);
      for (final (value, rating) in [
        (1, SongRating.liked),
        (-1, SongRating.disliked),
      ]) {
        rated = {
          'data': [
            {
              'attributes': {'value': value},
            },
          ],
        };
        expect((await apple.editor.standing('7')).rating, rating);
      }
      log.clear();
      for (final rating in SongRating.values) {
        await apple.editor.rate('7', rating);
      }
      expect(
        [
          for (final request in log)
            '${request.method} ${request.url.path} ${request.body}',
        ],
        [
          'DELETE /v1/me/ratings/songs/7 ',
          'PUT /v1/me/ratings/songs/7 '
              '{"type":"rating","attributes":{"value":1}}',
          'PUT /v1/me/ratings/songs/7 '
              '{"type":"rating","attributes":{"value":-1}}',
        ],
      );
      expect(
        () => apple.editor.takeOut('p', '7'),
        throwsA(isA<ServiceException>()),
      );
    });

    test('finds an album by the codes of its songs, else by name', () async {
      Map<String, Object?> album(String id, int count, [String by = 'Ann']) => {
        'id': id,
        'attributes': {'name': 'Blue', 'artistName': by, 'trackCount': count},
      };
      final apple = client(
        (request) => switch (request.url.path) {
          '/v1/catalog/de/songs' => {
            'data': [
              {
                'id': '1',
                'relationships': {
                  'albums': {
                    'data': [album('deluxe', 20), album('right', 1)],
                  },
                },
              },
            ],
          },
          _ => {
            'results': {
              'albums': {
                'data': [album('cover', 1, 'Tribute'), album('named', 5)],
              },
              'artists': {
                'data': [
                  {
                    'id': '5',
                    'attributes': {'name': 'ann'},
                  },
                ],
              },
            },
          },
        },
        kept: app,
      );
      final coded = ServiceAlbum(
        id: 'x',
        name: 'Blue',
        artist: 'Ann',
        tracks: [_song.copyWith(isrc: 'USABC1234567')],
      );
      expect((await apple.writer.findAlbum(coded))?.id, 'right');
      expect(
        (await apple.writer.findAlbum(
          const ServiceAlbum(id: 'x', name: 'Blue', artist: 'Ann'),
        ))?.id,
        'named',
      );
      expect(await apple.writer.findArtist('Ann'), '5');
      expect(await apple.writer.findArtist('Bob'), isNull);
    });

    test('its own list of favorites is read as such', () async {
      final apple = client(
        (request) => switch (request.url.path) {
          '/v1/me/library/playlists' => {
            'data': [
              {
                'id': 'p.own',
                'attributes': {'name': 'Favourite Songs', 'canDelete': true},
              },
              {
                'id': 'p.marked',
                'attributes': {
                  'name': 'Lieblingstitel',
                  'canDelete': false,
                  'tags': ['favorited'],
                },
              },
            ],
          },
          '/v1/me/library/playlists/p.marked/tracks' => {
            'data': [
              {
                'id': 'i.1',
                'attributes': {
                  'name': 'Blue',
                  'artistName': 'Ann',
                  'playParams': {'catalogId': '77'},
                },
              },
            ],
          },
          _ => const <String, Object?>{},
        },
        kept: app,
      );
      final songs = await apple.writer.favorites();
      expect(songs.single.id, 'apple-music:77');
    });

    test('a playlist that is gone takes no songs', () async {
      final log = <http.Request>[];
      final apple = client((_) => null, kept: app, log: log);
      await expectLater(
        apple.writer.addSongs('p.1', ['1']),
        throwsA(isA<ServiceException>()),
      );
      expect(jsonDecode(log.single.body), {
        'data': [
          {'id': '1', 'type': 'songs'},
        ],
      });
    });

    group('where Apple fails', () {
      const list = ServicePlaylist(id: 'p.1', name: 'Road');
      const tracks = '/v1/me/library/playlists/p.1/tracks';

      test('at a long page it is asked for shorter ones', () async {
        final log = <http.Request>[];
        final apple = client(
          (request) {
            if (request.url.path != tracks) return null;
            final query = request.url.queryParameters;
            final size = int.parse(query['limit']!);
            if (size > 25) return 500;
            final from = int.parse(query['offset'] ?? '0');
            return {
              'data': [
                for (var i = from; i < from + size && i < 60; i++) song('i.$i'),
              ],
              if (from + size < 60) 'next': '$tracks?offset=${from + size}',
            };
          },
          kept: app,
          log: log,
        );
        final songs = await apple.playlistTracks(list);
        expect(songs!.map((song) => song.id), [
          for (var i = 0; i < 60; i++) 'apple-music:i.$i',
        ]);
        // The long page twice, then three short ones and no long one again.
        expect(
          [
            for (final request in log)
              if (request.url.path == tracks)
                request.url.queryParameters['limit'],
          ],
          ['100', '100', '25', '25', '25'],
        );
      });

      test('at a list of songs they come along with the playlist', () async {
        var total = 2;
        final apple = client(
          (request) => switch (request.url.path) {
            tracks => 500,
            '/v1/me/library/playlists/p.1' => {
              'data': [
                {
                  'id': 'p.1',
                  'relationships': {
                    'tracks': {
                      'data': [song('i.1'), song('i.2')],
                      'meta': {'total': total},
                    },
                  },
                },
              ],
            },
            _ => null,
          },
          kept: app,
        );
        expect(await apple.playlistTracks(list), hasLength(2));
        // A part of them would look like songs taken out.
        total = 3;
        await expectLater(
          apple.playlistTracks(list),
          throwsA(
            isA<ServiceException>().having(
              (error) => error.status,
              'status',
              500,
            ),
          ),
        );
      });

      const albums = [
        ServiceAlbum(
          id: 'apple-music:album:l.1',
          name: 'One',
          artist: 'Ann',
          count: 7,
        ),
        ServiceAlbum(id: 'apple-music:album:l.2', name: 'Two', artist: 'Bob'),
        ServiceAlbum(id: 'apple-music:album:l.3', name: 'Three', artist: 'Cy'),
      ];

      test('the songs of albums come side by side, their codes once', () async {
        final log = <http.Request>[];
        final gates = <String, Completer<void>>{};
        final apple = AppleMusicClient(
          session: AppleMusicSession(user: user, app: app),
          onSession: (_) async {},
          web: ServiceHttp(
            pace: RequestPace(Duration.zero),
            client: MockClient((request) async {
              log.add(request);
              final parts = request.url.pathSegments;
              if (parts.last != 'tracks') {
                return http.Response('{"data": [{"id": "de"}]}', 200);
              }
              final id = parts[parts.length - 2];
              await (gates[id] = Completer<void>()).future;
              return http.Response(
                jsonEncode({
                  'data': [song('i.$id', catalogId: id.substring(2))],
                }),
                200,
              );
            }),
          ),
        );
        final reading = apple.withSongs([
          ...albums,
          for (var i = 4; i < 10; i++)
            ServiceAlbum(id: 'apple-music:album:l.$i', name: '$i', artist: ''),
        ]);
        await pumpEventQueue();
        expect(gates, hasLength(4));
        // One that takes long does not hold up the rest.
        for (var i = 2; i < 10; i++) {
          gates['l.$i']!.complete();
          await pumpEventQueue();
        }
        gates['l.1']!.complete();
        final read = await reading;
        expect(read.map((album) => album.name).take(4), [
          'One',
          'Two',
          'Three',
          '4',
        ]);
        expect(read[0].tracks.single.albumArtist, 'Ann');
        expect(read[0].tracks.single.totalTracks, 7);
        expect(read[1].tracks.single.albumArtist, 'Bob');
        expect(read[1].tracks.single.totalTracks, isNull);
        // One for each album, the country and all the codes.
        expect(log, hasLength(11));
        expect(log.last.url.queryParameters['ids']!.split(','), hasLength(9));
      });

      test('at the songs of an album the others still come', () async {
        final apple = client(
          (request) => switch (request.url.path) {
            '/v1/me/library/albums/l.1/tracks' => {
              'data': [song('i.1')],
            },
            // An album without songs is no failure.
            '/v1/me/library/albums/l.2/tracks' => 404,
            _ => 500,
          },
          kept: app,
        );
        final read = await apple.withSongs(albums);
        expect(read.map((album) => (album.name, album.tracks.length)), [
          ('One', 1),
          ('Two', 0),
        ]);
      });

      test('as a whole it is asked for no more albums', () async {
        final log = <http.Request>[];
        final apple = client((_) => 403, kept: app, log: log);
        await expectLater(
          apple.withSongs([
            for (var i = 0; i < 25; i++)
              ServiceAlbum(id: 'apple-music:album:l.$i', name: '', artist: ''),
          ]),
          throwsA(isA<ServiceException>()),
        );
        expect(log, hasLength(4));
      });

      test('at the pictures of artists their names still come', () async {
        final apple = client(
          (request) => request.url.queryParameters.containsKey('include')
              ? 500
              : {
                  'data': [
                    {
                      'id': 'r.1',
                      'attributes': {'name': 'Ann'},
                    },
                  ],
                },
          kept: app,
        );
        expect((await _all(apple.artists())).single.name, 'Ann');
      });

      test('to end a list it is not read forever', () async {
        var asked = 0;
        final apple = client((request) {
          asked++;
          return {
            'data': [
              {
                'id': 'l.1',
                'attributes': {'name': 'One'},
              },
            ],
            'next': '/v1/me/library/albums?offset=100',
          };
        }, kept: app);
        await _all(apple.albums());
        expect(asked, 2);
      });
    });
  });

  test('no answer in time is not the same as no connection', () {
    fakeAsync((async) {
      var asked = 0;
      final web = ServiceHttp(
        pace: RequestPace(Duration.zero),
        client: MockClient((_) {
          asked++;
          return Completer<http.Response>().future;
        }),
      );
      Object? said;
      web
          .send(
            () => http.Request('GET', Uri.https('example.com')),
            attempts: 2,
          )
          .then<void>((_) {}, onError: (Object error) => said = error);
      async.elapse(const Duration(seconds: 59));
      expect(said, isNull);
      async.elapse(const Duration(seconds: 5));
      expect(asked, 2);
      expect((said! as ServiceException).problem, ServiceProblem.slow);
    });
  });

  test('waits as asked, then says that the service is busy', () async {
    final waits = <Duration>[];
    var asked = 0;
    final web = ServiceHttp(
      pace: RequestPace(Duration.zero),
      wait: (time) async => waits.add(time),
      client: MockClient((_) async {
        asked++;
        return http.Response('', 429, headers: {'retry-after': '3'});
      }),
    );
    await expectLater(
      web.send(() => http.Request('GET', Uri.https('example.com'))),
      throwsA(
        isA<ServiceException>().having(
          (error) => error.problem,
          'problem',
          ServiceProblem.busy,
        ),
      ),
    );
    expect(asked, 4);
    expect(waits, List.filled(3, const Duration(seconds: 3)));
  });
}
