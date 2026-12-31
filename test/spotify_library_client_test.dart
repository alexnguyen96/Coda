import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/wire_message.dart';
import 'package:mornye/utils/request_pace.dart';

Uint8List _bytes(void Function(WireWriter message) write) {
  final writer = WireWriter();
  write(writer);
  return writer.take();
}

/// A number with its sign folded into the lowest bit.
void _signed(WireWriter message, int field, int value) =>
    message.number(field, value < 0 ? -value * 2 - 1 : value * 2);

List<int> _gid(int number) => List.filled(16, 0)..[15] = number;
String _uri(String kind, int number) =>
    'spotify:$kind:${spotifyId(_gid(number))}';

void _picture(WireWriter image, int byte, int width) {
  image.bytes(1, List.filled(20, byte));
  _signed(image, 3, width);
}

/// Stands in for Spotify, in the formats it answers in.
class _Spotify {
  final log = <http.Request>[];

  /// The saved songs and albums with the second each was saved.
  Map<String, int> saved = {};
  Map<String, int> followed = {};
  Map<String, Map<String, Object?>> playlists = {};
  Map<String, List<String>> songsOf = {};
  Set<int> missing = {};
  List<String> searched = [];

  /// The most rows in one answer.
  int page = 1000;
  bool answersMany = true;
  String access = 'access';
  String? badge = 'badge';
  int renewals = 0;

  late final web = ServiceHttp(
    pace: RequestPace(Duration.zero),
    wait: (_) async {},
    client: MockClient((request) async {
      log.add(request);
      return switch (_answer(request)) {
        final http.Response response => response,
        final Uint8List bytes => http.Response.bytes(bytes, 200),
        final Object json => http.Response.bytes(
          utf8.encode(jsonEncode(json)),
          200,
        ),
        null => http.Response('', 404),
      };
    }),
  );

  /// Whether a song asked about is saved.
  bool heart = false;

  Iterable<String> get paths => log.map((request) => request.url.path);

  Object? _answer(http.Request request) {
    final path = request.url.path;
    switch (request.url.host) {
      case 'clienttoken.spotify.com':
        final asked = WireMessage.parse(request.bodyBytes);
        expect(asked.number(1), 1);
        expect(asked.message(2).text(2), spotifyDesktopApp);
        expect(asked.message(2).message(3).text(2), 'device');
        final badge = this.badge;
        return badge == null
            ? http.Response('', 400)
            : _bytes(
                (answer) => answer
                  ..number(1, 1)
                  ..message(2, (granted) {
                    granted
                      ..text(1, badge)
                      ..number(2, 1209600);
                  }),
              );
      case 'accounts.spotify.com':
        renewals++;
        access = 'access$renewals';
        return {
          'access_token': access,
          'refresh_token': 'refresh$renewals',
          'expires_in': 3600,
        };
      case 'spclient.wg.spotify.com':
        if (request.headers['authorization'] != 'Bearer $access') {
          return http.Response('', 401);
        }
        expect(request.headers['client-token'], badge);
      default:
        fail('A token went to ${request.url.host}');
    }
    final query = request.url.queryParameters;
    final from = int.parse(query['from'] ?? '0');
    List<T> part<T>(List<T> all) => all.skip(from).take(page).toList();
    if (path == '/playlist/v2/user/ann%20b/rootlist') {
      final rows = part([...playlists.entries]);
      return {
        'length': playlists.length,
        'contents': {
          'items': [
            for (final row in rows) {'uri': row.key},
          ],
          'metaItems': [for (final row in rows) row.value],
        },
      };
    }
    if (path.startsWith('/playlist/v2/playlist/') && request.method == 'GET') {
      final songs = songsOf[path.split('/').last];
      return songs == null
          ? http.Response('', 403)
          : {
              'length': songs.length,
              'contents': {
                'items': [
                  for (final uri in part(songs)) {'uri': uri},
                ],
              },
            };
    }
    if (path.startsWith('/user-profile-view/v3/profile/')) {
      return switch (path.split('/').last) {
        'ann%20b' => {'name': 'Ann'},
        'bob' => {'name': 'Bob'},
        _ => null,
      };
    }
    if (path == '/collection/v2/paging') return _collection(request);
    if (path == '/collection/v2/write') return Uint8List(0);
    if (path == '/collection/v2/contains') {
      return _bytes((found) => found.bytes(1, [heart ? 1 : 0]));
    }
    if (path == '/extended-metadata/v0/extended-metadata') {
      return answersMany ? _many(request) : http.Response('', 400);
    }
    if (path.startsWith('/metadata/4/')) {
      final [..., kind, id] = path.split('/');
      return _about(kind, int.parse(id.substring(30), radix: 16));
    }
    if (path.startsWith('/context-resolve/v1/spotify:search:')) {
      searched.add(path.split(':').last);
      return {
        'pages': [
          {
            'tracks': [
              {'uri': _uri('track', 1)},
              {'uri': _uri('track', 2)},
            ],
          },
        ],
      };
    }
    if (path == '/playlist/v2/playlist') {
      return {'uri': 'spotify:playlist:made', 'revision': 'AA=='};
    }
    return path.endsWith('/changes') ? const <String, Object?>{} : null;
  }

  Object _collection(http.Request request) {
    final asked = WireMessage.parse(request.bodyBytes);
    expect(asked.text(1), 'ann b');
    expect(
      request.headers['accept'],
      'application/vnd.collection-v2.spotify.proto',
    );
    final all = asked.text(2) == 'artist' ? followed : saved;
    final from = int.tryParse(asked.text(3)) ?? 0;
    // Spotify lists them by address, not by time.
    final uris = all.keys.toList()..sort();
    return _bytes((answer) {
      for (final uri in uris.skip(from).take(page)) {
        answer.message(1, (item) {
          item.text(1, uri);
          final time = all[uri]!;
          time < 0 ? item.number(3, 1) : item.number(2, time);
        });
      }
      if (from + page < uris.length) answer.text(2, '${from + page}');
      answer.text(3, 'sync');
    });
  }

  Uint8List _many(http.Request request) {
    final asked = WireMessage.parse(request.bodyBytes).messages(2);
    final kind = asked.first.message(2).number(1);
    return _bytes(
      (answer) => answer
        ..message(1, (_) {})
        ..message(2, (list) {
          list.number(2, kind);
          for (final uri in asked.map((entity) => entity.text(1))) {
            final about = _about(
              const {8: 'artist', 9: 'album', 10: 'track'}[kind]!,
              BigInt.parse(
                spotifyHexId(uri.split(':').last)!,
                radix: 16,
              ).toInt(),
            );
            list.message(3, (entity) {
              entity
                ..message(
                  1,
                  (head) => head.number(1, about == null ? 404 : 200),
                )
                ..text(2, uri);
              if (about == null) return;
              entity.message(3, (any) {
                any
                  ..text(1, 'type.googleapis.com/spotify.metadata.Thing')
                  ..bytes(2, about);
              });
            });
          }
        }),
    );
  }

  Uint8List? _about(String kind, int number) {
    if (missing.contains(number)) return null;
    void artist(WireWriter message, String name) => message
      ..bytes(1, _gid(90))
      ..text(2, name);
    void album(WireWriter message) {
      message
        ..bytes(1, _gid(50))
        ..text(2, 'Blue')
        ..message(3, (by) => artist(by, 'Ann'))
        ..number(4, 2)
        ..message(6, (date) {
          _signed(date, 1, 2015);
          _signed(date, 2, 2);
          _signed(date, 3, 16);
        })
        ..message(17, (group) {
          group
            ..message(1, (image) => _picture(image, 0xaa, 300))
            ..message(1, (image) => _picture(image, 0x0b, 640))
            ..message(1, (image) => _picture(image, 0xcc, 64));
        });
    }

    return _bytes((message) {
      switch (kind) {
        case 'track':
          message
            ..bytes(1, _gid(number))
            ..text(2, 'Song $number')
            ..message(3, album)
            ..message(4, (by) => artist(by, 'Ann'))
            ..message(4, (by) => artist(by, 'Bob'));
          _signed(message, 5, number);
          _signed(message, 6, 1);
          _signed(message, 7, 61500);
          message
            ..number(9, 1)
            ..message(10, (code) {
              code
                ..text(1, 'isrc')
                ..text(2, 'usabc123456$number');
            })
            // A field from after this was written.
            ..bytes(999, [1, 2, 3]);
        case 'album':
          album(message);
          message
            ..message(11, (disc) {
              _signed(disc, 1, 1);
              disc.message(3, (song) => song.bytes(1, _gid(1)));
            })
            ..message(11, (disc) {
              _signed(disc, 1, 2);
              disc.message(3, (song) => song.bytes(1, _gid(2)));
            });
        case 'artist':
          artist(message, 'Artist $number');
          message.message(11, (image) => _picture(image, 0xdd, 160));
      }
    });
  }
}

/// All rows of a list that comes in parts.
Future<List<T>> _all<T>(Stream<ServicePart<T>> parts) async => [
  await for (final part in parts) ...part.rows,
];

Map<String, Object?> _playlist(
  String name, {
  String owner = 'ann b',
  Map<String, Object?>? looks,
}) => {
  'revision': 'r-$name',
  'length': 3,
  'ownerUsername': owner,
  'attributes': {
    'name': name,
    ...?looks,
    if (looks == null)
      'pictureSize': [
        {'targetName': 'default', 'url': 'https://i.scdn.co/image/$name-300'},
        {'targetName': 'large', 'url': 'https://i.scdn.co/image/$name-640'},
      ],
  },
};

/// What a change of a playlist adds.
Map<String, dynamic> _added(http.Request request) =>
    switch (jsonDecode(request.body)) {
      {
        'deltas': [
          {'ops': [{'kind': 'ADD', 'add': final Map<String, dynamic> it}]},
        ],
      } =>
        it,
      final other => fail('$other'),
    };

void main() {
  late _Spotify spotify;
  late List<SpotifySession> kept;

  SpotifyPass pass({String user = 'ann b', DateTime? expires}) => SpotifyPass(
    SpotifySession(
      clientId: spotifyDesktopApp,
      access: 'access',
      refresh: 'refresh',
      expires: expires ?? DateTime.now().add(const Duration(hours: 1)),
      user: user,
      device: 'device',
    ),
    onSession: (session) async => kept.add(session),
  );

  SpotifyLibraryClient client([SpotifyPass? as]) => SpotifyLibraryClient(
    as ?? pass(),
    web: spotify.web,
    now: () => DateTime.fromMillisecondsSinceEpoch(1786645835061),
  );

  const liked = ServicePlaylist(id: SpotifyClient.likedId, name: 'Liked Songs');

  setUp(() {
    spotify = _Spotify();
    kept = [];
  });

  test('ids turn into the bytes behind them and back', () {
    // From an answer of Spotify's: the album "Let It Reign".
    const id = '05EUFesm2wcq95fTcyLFBm';
    const hex = '02ffdcb16ea546a2aa1223385f11fe18';
    expect(spotifyHexId(id), hex);
    expect(
      spotifyId([
        for (var i = 0; i < 32; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]),
      id,
    );
    expect(spotifyHexId('short'), isNull);
    expect(spotifyHexId('Z' * 22), isNull);
    expect(spotifyHexId('05EUFesm2wcq95fTcyLFB-'), isNull);
    expect(spotifyId([1, 2]), isNull);
  });

  test('messages are written and read as the format has them', () {
    expect(
      _bytes(
        (message) => message
          ..number(1, 300)
          ..text(2, 'hi')
          ..message(3, (_) {}),
      ),
      [0x08, 0xac, 0x02, 0x12, 0x02, 0x68, 0x69, 0x1a, 0x00],
    );
    final read = WireMessage.parse([
      // Kinds nothing here uses, then the same field twice.
      ...[0x21, 1, 2, 3, 4, 5, 6, 7, 8, 0x2d, 1, 2, 3, 4],
      ...[0x08, 0x05, 0x08, 0x06],
    ]);
    expect(read.number(1), 6);
    expect(read.signed(1), 3);
    expect(WireMessage.parse([0x08, 0x05]).signed(1), -3);
    expect(read.has(9), isFalse);
    expect(read.text(9), isEmpty);
    for (final broken in [
      [0x08],
      [0x12, 0x05, 0x68],
      [0x00, 0x01],
      [0x0b],
      [0x08, ...List.filled(11, 0xff)],
      [0x12, ...List.filled(9, 0xff), 0x01],
    ]) {
      expect(() => WireMessage.parse(broken), throwsFormatException);
    }
  });

  group('the library', () {
    test('lists the playlists of every page with their owners', () async {
      spotify
        ..page = 2
        ..playlists = {
          'spotify:playlist:one': _playlist('One'),
          'spotify:start-group:1:Folder': const {},
          'spotify:playlist:two': _playlist(
            'Two',
            owner: 'bob',
            looks: {'picture': base64Encode(List.filled(20, 12))},
          ),
          'spotify:end-group:1': const {},
          'spotify:playlist:gone': const {},
          'spotify:user:spotify:playlist:three': _playlist(
            'Three',
            owner: 'spotify',
          ),
          'spotify:playlist:four': _playlist(
            'Four',
            owner: 'hidden',
            looks: const {},
          ),
        }
        ..saved = {_uri('track', 1): 5, _uri('album', 3): 6};
      final listed = await client().playlists();
      expect(listed.map((row) => (row.id, row.name, row.owner, row.count)), [
        (SpotifyClient.likedId, 'Liked Songs', '', 1),
        ('one', 'One', 'Ann', 3),
        ('two', 'Two', 'Bob', 3),
        ('three', 'Three', 'Spotify', 3),
        ('four', 'Four', '', 3),
      ]);
      expect(listed[1].cover, 'https://i.scdn.co/image/One-640');
      expect(listed[2].cover, 'https://i.scdn.co/image/${'0c' * 20}');
      // Most playlists people make have none.
      expect(listed[4].cover, isNull);
      expect(listed[1].revision, 'r-One');
    });

    test('a list that lost a part is no list of playlists gone', () async {
      final web = ServiceHttp(
        pace: RequestPace(Duration.zero),
        client: MockClient(
          (request) async => request.url.host == 'clienttoken.spotify.com'
              ? http.Response('', 400)
              : http.Response(
                  jsonEncode({
                    'length': 1,
                    'contents': {
                      'items': [
                        {'uri': 'spotify:playlist:a'},
                      ],
                    },
                  }),
                  200,
                ),
        ),
      );
      await expectLater(
        SpotifyLibraryClient(pass(), web: web).playlists(),
        throwsA(isA<ServiceException>()),
      );
    });

    test('reads the songs of a playlist in order', () async {
      spotify
        ..page = 2
        ..missing = {4}
        ..songsOf = {
          'p': [
            _uri('track', 2),
            'spotify:episode:${spotifyId(_gid(7))}',
            _uri('track', 1),
            _uri('track', 4),
            'spotify:local:Ann+Lee:Home%20Tapes:One%3A+Two:125',
            _uri('track', 2),
          ],
        };
      final songs = await client().playlistTracks(
        const ServicePlaylist(id: 'p', name: 'P'),
      );
      expect(songs!.map((song) => song.name), [
        'Song 2',
        'Song 1',
        'One: Two',
        'Song 2',
      ]);
      final song = songs[1];
      expect(song.id, _uri('track', 1));
      expect(song.artistName, 'Ann, Bob');
      expect(song.albumName, 'Blue');
      expect(song.albumArtist, 'Ann');
      expect(song.coverUrl, 'https://i.scdn.co/image/${'0b' * 20}');
      expect(song.duration, 62);
      expect(song.trackNumber, 1);
      expect(song.discNumber, 1);
      expect(song.releaseDate, '2015-02-16');
      expect(song.albumType, 'single');
      expect(song.explicit, isTrue);
      expect(song.isrc, 'USABC1234561');
      expect(
        song.externalUrl,
        'https://open.spotify.com/track/${spotifyId(_gid(1))}',
      );
      final own = songs[2];
      expect(own.artistName, 'Ann Lee');
      expect(own.albumName, 'Home Tapes');
      expect(own.duration, 125);
      expect(
        spotify.paths.where((path) => path.contains('metadata')),
        hasLength(1),
      );
    });

    test('a playlist whose songs are kept back is no failure', () async {
      expect(
        await client().playlistTracks(const ServicePlaylist(id: 'x', name: '')),
        isNull,
      );
    });

    test('liked songs come newest first, without those taken out', () async {
      spotify
        ..page = 2
        ..saved = {
          _uri('track', 1): 10,
          _uri('track', 2): 30,
          _uri('track', 3): -1,
          _uri('album', 5): 40,
          _uri('track', 6): 20,
        };
      final reader = client();
      final songs = await reader.playlistTracks(liked);
      expect(songs!.map((song) => song.name), ['Song 2', 'Song 6', 'Song 1']);

      Future<String?> revision() async =>
          (await client().playlists()).single.revision;
      final before = await revision();
      expect(await revision(), before);
      spotify.saved = {...spotify.saved}..remove(_uri('track', 6));
      expect(await revision(), isNot(before));
      spotify.saved = {};
      expect(await client().playlists(), isEmpty);
    });

    test('albums come with their songs from every disc', () async {
      spotify.saved = {_uri('album', 5): 1, _uri('album', 6): 2};
      final albums = await _all(client().albums());
      expect(albums.map((album) => album.id), [
        _uri('album', 6),
        _uri('album', 5),
      ]);
      final album = albums.first;
      expect(album.name, 'Blue');
      expect(
        album.added!.isAtSameMomentAs(
          DateTime.fromMillisecondsSinceEpoch(2000, isUtc: true),
        ),
        isTrue,
      );
      expect(album.artist, 'Ann');
      expect(album.year, '2015');
      expect(album.cover, endsWith('0b' * 20));
      expect(album.tracks.map((song) => song.name), ['Song 1', 'Song 2']);
      expect(album.tracks.first.totalTracks, 2);
    });

    test('many albums come a part at a time', () async {
      spotify.saved = {for (var i = 1; i <= 70; i++) _uri('album', i): i};
      final parts = await client().albums().toList();
      expect(parts.map((part) => part.rows.length), [50, 20]);
      expect(parts.map((part) => part.total), [70, 70]);
    });

    test('artists come with their picture', () async {
      spotify.followed = {_uri('artist', 8): 1};
      final artist = (await _all(client().artists())).single;
      expect(artist.id, _uri('artist', 8));
      expect(artist.name, 'Artist 8');
      expect(artist.added!.millisecondsSinceEpoch, 1000);
      expect(artist.picture, 'https://i.scdn.co/image/${'dd' * 20}');
    });

    test('asks song by song when Spotify answers for one only', () async {
      spotify
        ..answersMany = false
        ..missing = {2}
        ..saved = {for (var i = 1; i < 4; i++) _uri('track', i): i};
      final songs = await client().playlistTracks(liked);
      expect(songs!.map((song) => song.name), ['Song 3', 'Song 1']);
      expect(
        spotify.paths.where((path) => path.startsWith('/metadata/4/track/')),
        hasLength(3),
      );
    });
  });

  group('the sign-in', () {
    test('tells the name of the account', () async {
      expect(await client().account(), 'Ann');
      await expectLater(
        client(pass(user: '')).account(),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.problem,
            'problem',
            ServiceProblem.nameless,
          ),
        ),
      );
    });

    test('is renewed once for all who ask, and kept whole', () async {
      final shared = pass(expires: DateTime.now());
      await Future.wait([
        client(shared).account(),
        _all(client(shared).albums()),
        _all(client(shared).artists()),
      ]);
      expect(spotify.renewals, 1);
      final session = SpotifySession.fromJson(kept.single.toJson())!;
      expect(session.refresh, 'refresh1');
      expect(session.user, 'ann b');
      expect(session.device, 'device');
      expect(session.isDesktop, isTrue);
      expect(
        spotify.paths.where((path) => path == '/v1/clienttoken'),
        hasLength(1),
      );
    });

    test('is renewed when Spotify turns it down', () async {
      spotify.access = 'another';
      expect(await client().account(), 'Ann');
      expect(kept.single.access, 'access1');
    });

    test('goes on without a token for the app', () async {
      spotify.badge = null;
      expect(await client().account(), 'Ann');
    });
  });

  group('a copy to Spotify', () {
    test('finds songs by code or name, and never a wrong one', () async {
      Track track(String name, {String artist = 'Ann', String? isrc}) => Track(
        id: 'x',
        name: name,
        artistName: artist,
        albumName: '',
        duration: 62,
        isrc: isrc,
      );
      final found = await client().find([
        track('Song 2 (Live)', artist: 'Ann & Friends'),
        track('Lied & Zwei', isrc: 'USABC1234562'),
        track('Song 9'),
        track('Song 1', artist: 'Carl'),
        track('x').copyWith(id: _uri('track', 44)),
      ]);
      expect(found, [
        _uri('track', 2),
        _uri('track', 2),
        null,
        null,
        _uri('track', 44),
      ]);
      expect(spotify.searched[1], 'Lied+%26+Zwei+Ann');
    });

    test('makes the playlist, fills it and puts it on the list', () async {
      final songs = [for (var i = 0; i < 101; i++) _uri('track', i)];
      await client().createPlaylist('Road', songs);
      final [_, make, first, second, list] = spotify.log;
      expect(jsonDecode(make.body), {
        'ops': [
          {
            'kind': 'UPDATE_LIST_ATTRIBUTES',
            'updateListAttributes': {
              'newAttributes': {
                'values': {'name': 'Road'},
              },
            },
          },
        ],
      });
      expect(first.url.path, '/playlist/v2/playlist/made/changes');
      expect(_added(first)['items'], hasLength(100));
      expect(_added(first)['addLast'], isTrue);
      expect(_added(second)['items'], hasLength(1));
      expect(list.url.path, '/playlist/v2/user/ann%20b/rootlist/changes');
      expect(_added(list), {
        'items': [
          {
            'uri': 'spotify:playlist:made',
            'attributes': {'timestamp': '1786645835061', 'public': false},
          },
        ],
        'addFirst': true,
      });
    });
  });

  group('adds to the library', () {
    test('songs in their order, albums, and artists apart', () async {
      final writer = client().writer;
      await writer.addFavorites([_uri('track', 1), _uri('track', 2)]);
      await writer.addAlbums([_uri('album', 3)]);
      await writer.addArtists([_uri('artist', 4)]);
      final writes = [
        for (final request in spotify.log)
          if (request.url.path == '/collection/v2/write') request,
      ];
      expect(
        writes.map((request) => request.headers['content-type']),
        everyElement('application/vnd.collection-v2.spotify.proto'),
      );
      final [songs, albums, artists] = [
        for (final request in writes) WireMessage.parse(request.bodyBytes),
      ];
      expect(songs.text(1), 'ann b');
      expect(songs.text(2), 'collection');
      expect(songs.messages(3).map((item) => item.text(1)), [
        _uri('track', 1),
        _uri('track', 2),
      ]);
      // The last one is the latest, and none is from the future.
      expect(songs.messages(3).map((item) => item.number(2)), [
        1786645834,
        1786645835,
      ]);
      expect(songs.messages(3).any((item) => item.flag(3)), isFalse);
      expect(albums.text(2), 'collection');
      expect(artists.text(2), 'artist');
      expect(artists.message(3).text(1), _uri('artist', 4));
    });

    test('changes single songs and playlists', () async {
      final editor = client().editor;
      for (final (heart, rating) in [
        (true, SongRating.liked),
        (false, SongRating.none),
      ]) {
        spotify.heart = heart;
        final standing = await editor.standing(_uri('track', 1));
        expect(standing.rating, rating);
        expect(standing.places, isNull);
      }
      final asked = WireMessage.parse(spotify.log.last.bodyBytes);
      expect(asked.text(1), 'ann b');
      expect(asked.text(2), 'collection');
      expect(asked.message(3).text(1), _uri('track', 1));

      await editor.rate(_uri('track', 1), SongRating.none);
      final gone = WireMessage.parse(spotify.log.last.bodyBytes).message(3);
      expect(gone.text(1), _uri('track', 1));
      expect(gone.flag(3), isTrue);
      await editor.rate(_uri('track', 1), SongRating.liked);
      final back = WireMessage.parse(spotify.log.last.bodyBytes).message(3);
      expect(back.flag(3), isFalse);
      expect(back.number(2), 1786645835);

      Object? change() {
        final body = jsonDecode(utf8.decode(spotify.log.last.bodyBytes));
        return ((((body as Map)['deltas'] as List).single as Map)['ops']
                as List)
            .single;
      }

      await editor.takeOut('road', _uri('track', 1));
      expect(spotify.paths.last, '/playlist/v2/playlist/road/changes');
      expect(change(), {
        'kind': 'REM',
        'rem': {
          'items': [
            {'uri': _uri('track', 1)},
          ],
          'itemsAsKey': true,
        },
      });
      await editor.renamePlaylist('road', 'Rain');
      expect(change(), {
        'kind': 'UPDATE_LIST_ATTRIBUTES',
        'updateListAttributes': {
          'newAttributes': {
            'values': {'name': 'Rain'},
          },
        },
      });
      await editor.deletePlaylist('road');
      expect(spotify.paths.last, '/playlist/v2/user/ann%20b/rootlist/changes');
      expect(change(), {
        'kind': 'REM',
        'rem': {
          'items': [
            {'uri': 'spotify:playlist:road'},
          ],
          'itemsAsKey': true,
        },
      });
    });

    test('many go in several requests', () async {
      await client().writer.addFavorites([
        for (var i = 0; i < 120; i++) _uri('track', i),
      ]);
      expect(
        spotify.paths.where((path) => path == '/collection/v2/write'),
        hasLength(3),
      );
    });

    test('finds an album and an artist by the songs there are', () async {
      final writer = client().writer;
      const song = Track(
        id: 'x',
        name: 'Song 1',
        artistName: 'Ann',
        albumName: 'Blue',
        duration: 61,
      );
      const album = ServiceAlbum(
        id: 'apple-music:album:1',
        name: 'Blue',
        artist: 'Ann',
        tracks: [song],
      );
      final found = await writer.findAlbum(album);
      expect(found?.id, _uri('album', 50));
      expect(found?.count, 2);
      expect(spotify.searched, ['Song+1+Ann']);
      expect(
        await writer.findAlbum(
          const ServiceAlbum(id: 'y', name: 'Red', artist: 'Ann'),
        ),
        isNull,
      );
      expect(await writer.findArtist('BOB', song: song), _uri('artist', 90));
      expect(await writer.findArtist('Carl'), isNull);
    });

    test('the songs with a heart are the favorites', () async {
      spotify.saved = {_uri('track', 1): 5, _uri('track', 2): 9};
      final songs = await client().writer.favorites();
      expect(songs.map((song) => song.name), ['Song 2', 'Song 1']);
    });

    test('a new playlist is on the list at once', () async {
      expect(await client().writer.makePlaylist('Road'), 'made');
      expect(spotify.paths.last, '/playlist/v2/user/ann%20b/rootlist/changes');
    });

    test('tells which playlists the person may add to', () async {
      spotify.playlists = {
        'spotify:playlist:own': _playlist('Own'),
        'spotify:playlist:theirs': _playlist('Theirs', owner: 'bob'),
        'spotify:playlist:shared': _playlist(
          'Shared',
          owner: 'bob',
          looks: {'collaborative': true},
        ),
      };
      final lists = await client().playlists();
      expect(
        {for (final list in lists) list.name: list.editable},
        {'Own': true, 'Theirs': false, 'Shared': true},
      );
    });
  });
}
