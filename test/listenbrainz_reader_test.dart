import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/lastfm_pick.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_reader.dart';
import 'package:mornye/services/music_catalog.dart';
import 'package:mornye/services/scrobbling/listening_reader.dart';
import 'package:mornye/services/scrobbling/listening_shelves.dart';
import 'package:mornye/utils/request_pace.dart';

Map<String, Object?> _artists(List<String> names) => {
  'artists': [
    for (final name in names) {'artist_credit_name': name, 'join_phrase': ''},
  ],
};

/// ListenBrainz and the catalog, answering from memory.
class _Web {
  final asked = <http.Request>[];

  /// By the end of the path. Null answers that nothing is counted yet.
  final answers = <String, Object?>{};

  http.Client client() => MockClient((request) async {
    asked.add(request);
    for (final MapEntry(:key, :value) in answers.entries) {
      if (!'${request.url}'.contains(key)) continue;
      if (value == null) return http.Response('', 204);
      if (value is int) return http.Response('{"error":"no"}', value);
      return http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
    }
    return http.Response('', 204);
  });

  Iterable<Uri> get urls => asked.map((request) => request.url);
}

void main() {
  late _Web web;

  ListenBrainzReader reader({
    String server = 'https://api.listenbrainz.org',
    DateTime? now,
  }) => ListenBrainzReader(
    server: server,
    client: web.client(),
    pace: RequestPace(Duration.zero),
    now: () => now ?? DateTime.utc(2026, 12, 29),
  );

  ListeningShelves shelves({DateTime? now}) => ListeningShelves(
    reader: reader(now: now),
    catalog: MusicCatalog(
      client: web.client(),
      pace: RequestPace(Duration.zero),
    ),
    user: 'listener',
    now: () => now ?? DateTime.utc(2026, 12, 29),
  );

  setUp(() => web = _Web());

  test('reads top lists without a sign-in', () async {
    web.answers.addAll({
      '/stats/user/listener/release-groups': {
        'payload': {
          'release_groups': [
            {
              'release_group_name': 'Paper Boats',
              'artist_name': 'Aurora Lane & Kit',
              ..._artists(['Aurora Lane', 'Kit']),
              'listen_count': 12,
              'caa_id': 77,
              'caa_release_mbid': 'cover-1',
            },
            {
              'release_group_name': 'No Cover',
              'artist_name': 'Someone',
              'listen_count': 3,
              'caa_id': null,
              'caa_release_mbid': null,
            },
          ],
        },
      },
    });
    final albums = await reader().topAlbums(
      'listener',
      period: ListeningPeriod.month,
    );
    expect(albums, [
      (
        name: 'Paper Boats',
        // Of several, the one named first, which catalogs go by.
        artist: 'Aurora Lane',
        image: 'https://coverartarchive.org/release/cover-1/77-500.jpg',
        plays: 12,
      ),
      (name: 'No Cover', artist: 'Someone', image: null, plays: 3),
    ]);
    final request = web.asked.single;
    expect(request.url.queryParameters['range'], 'this_month');
    expect(request.headers.keys, isNot(contains('Authorization')));
    expect(request.headers['User-Agent'], startsWith('Coda/'));
  });

  test('the first days of a month count the one before', () async {
    web.answers['/stats/'] = null;
    final rows = await reader(
      now: DateTime.utc(2027, 1, 3),
    ).topTracks('listener', period: ListeningPeriod.month);
    // Nothing is counted yet for a new listener.
    expect(rows, isEmpty);
    expect(web.urls.single.queryParameters['range'], 'month');
  });

  test('a name with a slash stays one part of the address', () async {
    web.answers['/stats/'] = null;
    await reader().topArtists('a/b c', period: ListeningPeriod.overall);
    expect(web.urls.single.path, '/1/stats/user/a%2Fb%20c/artists');
  });

  test('listens of a week name song, album and cover', () async {
    web.answers['/user/listener/listens'] = {
      'payload': {
        'listens': [
          {
            'track_metadata': {
              'track_name': 'Low Tide',
              'artist_name': 'Aurora Lane feat. Kit',
              'release_name': 'Paper Boats',
              'mbid_mapping': {
                ..._artists(['Aurora Lane', 'Kit']),
                'caa_id': 5,
                'caa_release_mbid': 'r5',
                'recording_mbid': 'song-5',
              },
            },
          },
          {
            'track_metadata': {
              'track_name': 'Unknown to it',
              'artist_name': 'Nobody',
              'mbid_mapping': null,
            },
          },
          {'track_metadata': null},
        ],
      },
    };
    final rows = await reader().recentTracks(
      'listener',
      from: DateTime.utc(2025),
      to: DateTime.utc(2025, 1, 8),
    );
    expect(rows.map((row) => (row.name, row.artist, row.album, row.image)), [
      (
        'Low Tide',
        'Aurora Lane',
        'Paper Boats',
        'https://coverartarchive.org/release/r5/5-500.jpg',
      ),
      ('Unknown to it', 'Nobody', '', null),
    ]);
    expect(web.urls.single.queryParameters, {
      'count': '200',
      'min_ts': '1735689600',
      'max_ts': '1736294400',
    });
  });

  test('songs for you lead with what was never heard', () async {
    web.answers.addAll({
      '/cf/recommendation/user/listener/recording': {
        'payload': {
          'mbids': [
            for (var index = 0; index < 8; index++)
              {
                'recording_mbid': 'm$index',
                'latest_listened_at': index.isEven ? '2026-01-01' : null,
              },
          ],
        },
      },
      '/metadata/recording/': {
        for (var index = 0; index < 8; index++)
          'm$index': {
            'recording': {'name': 'Song $index'},
            'artist': {
              'name': 'Artist ${index ~/ 3} feat. Kit',
              'artists': [
                {'name': 'Artist ${index ~/ 3}'},
                {'name': 'Kit'},
              ],
            },
            'release': {
              'name': 'Record $index',
              'caa_id': index,
              'caa_release_mbid': 'r$index',
            },
          },
      },
    });
    final picks = await shelves().load(LastfmShelf.songs);
    // Three artists, with two songs each.
    expect(picks, hasLength(6));
    expect(
      picks.take(4).map((pick) => pick.name),
      unorderedEquals(['Song 1', 'Song 3', 'Song 5', 'Song 7']),
    );
    expect(picks.first.artist, isNot(contains('feat')));
    expect(picks.first.image, startsWith('https://coverartarchive.org/'));

    // Another day turns them.
    final next = await shelves(
      now: DateTime.utc(2026, 12, 30),
    ).load(LastfmShelf.songs);
    expect(next, hasLength(6));
  });

  test('artists and albums for you come from what is alike', () async {
    web.answers.addAll({
      '/stats/user/listener/artists': {
        'payload': {
          'artists': [
            for (var index = 0; index < 6; index++)
              {
                'artist_name': 'Known $index',
                'artist_mbid': 'known-$index',
                'listen_count': 9,
              },
          ],
        },
      },
      'labs.api.listenbrainz.org/similar-artists': [
        {'name': 'Known 1', 'score': 900},
        {'name': 'Fresh One', 'score': 800},
        {'name': 'Fresh Two', 'score': 100},
      ],
      '/search/artist?q=Fresh+One': {
        'data': [
          {'id': 1, 'name': 'Fresh One', 'picture_big': 'https://p/1.jpg'},
        ],
      },
      '/artist/1/albums': {
        'data': [
          for (final (title, kind, fans) in [
            ('Minor Album', 'album', 10),
            ('Best Album', 'album', 500),
            ('Big Single', 'single', 9000),
          ])
            {
              'id': title.length,
              'title': title,
              'record_type': kind,
              'fans': fans,
              'release_date': '2020-01-01',
              'cover_big': 'https://p/$fans.jpg',
              'explicit_lyrics': true,
            },
        ],
      },
      '/search/artist': {'data': <Object?>[]},
    });
    final artists = await shelves().load(LastfmShelf.artists);
    expect(artists.map((pick) => pick.name), ['Fresh One', 'Fresh Two']);
    expect(artists.first.image, 'https://p/1.jpg');

    final albums = await shelves().load(LastfmShelf.albums);
    expect(albums.single.name, 'Best Album');
    expect(albums.single.artist, 'Fresh One');
    expect(albums.single.explicit, isTrue);
  });

  test('a server of its own keeps its listener to itself', () async {
    web.answers['/stats/user/listener/artists'] = {
      'payload': {
        'artists': [
          {'artist_name': 'Known', 'artist_mbid': 'known', 'listen_count': 1},
        ],
      },
    };
    final own = reader(server: 'https://listens.example/api');
    await own.topArtists('listener', period: ListeningPeriod.overall);
    expect(await own.similarArtists('Known'), isEmpty);
    expect(web.urls.single.host, 'listens.example');
    expect(web.urls.single.path, '/api/1/stats/user/listener/artists');
  });

  test('the chart names a song once', () async {
    web.answers['/stats/sitewide/recordings'] = {
      'payload': {
        'recordings': [
          for (final plays in [9, 8])
            {
              'track_name': 'Same',
              'artist_name': 'Band',
              'listen_count': plays,
            },
        ],
      },
    };
    expect((await reader().chartTracks()).single.plays, 9);
  });

  test('a failure is not kept', () async {
    web.answers['/listens'] = 503;
    final source = reader();
    await expectLater(source.recentTracks('listener'), throwsException);
    web.answers['/listens'] = {
      'payload': {'listens': <Object?>[]},
    };
    expect(await source.recentTracks('listener'), isEmpty);
  });
}
