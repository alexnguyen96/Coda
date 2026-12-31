import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/service_feed.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/spotify_blend.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/apple_music_client.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/youtube_music_client.dart';
import 'package:mornye/utils/request_pace.dart';
import 'package:mornye/utils/spotify_address.dart';

typedef _Json = Map<String, Object?>;

/// Answers with a map as JSON, a text as it is and a number as a status.
ServiceHttp _web(
  Object? Function(http.Request request) answer,
  List<http.Request> log,
) => ServiceHttp(
  pace: RequestPace(Duration.zero),
  wait: (_) async {},
  client: MockClient((request) async {
    log.add(request);
    return switch (answer(request)) {
      final int status => http.Response('', status),
      final String text => http.Response.bytes(utf8.encode(text), 200),
      final Object json => http.Response.bytes(
        utf8.encode(jsonEncode(json)),
        200,
      ),
      null => http.Response('', 404),
    };
  }),
);

/// What a page shows, in one line for each shelf.
List<String> _lines(ServiceFeed feed) => [
  for (final shelf in feed.shelves)
    '${shelf.title}${shelf.day == null ? '' : '${shelf.day}'.substring(0, 10)}'
        ': ${[for (final tile in shelf.tiles) '${tile.kind.name} ${tile.name}'].join(', ')}',
];

void main() {
  final log = <http.Request>[];
  setUp(log.clear);

  group('Spotify', () {
    String id(int number) => '$number'.padLeft(22, '0');

    SpotifyLibraryClient client(
      Object? Function(String name, _Json variables, String hash) answer, {
      Object? Function(http.Request request)? other,
    }) => SpotifyLibraryClient(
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
      web: _web((request) {
        switch (request.url.host) {
          case 'clienttoken.spotify.com':
            return 400;
          case 'api-partner.spotify.com':
            expect(request.headers['authorization'], 'Bearer access');
            expect(request.url.path, '/pathfinder/v2/query');
            final asked = jsonDecode(request.body) as _Json;
            final kept = (asked['extensions']! as _Json)['persistedQuery'];
            return answer(
              '${asked['operationName']}',
              asked['variables']! as _Json,
              '${(kept! as _Json)['sha256Hash']}',
            );
          case 'spclient.wg.spotify.com':
            return other?.call(request);
          default:
            // The web player's pages are for anyone, and get no token.
            expect(request.headers.keys, isNot(contains('authorization')));
            return other?.call(request);
        }
      }, log),
    );

    _Json label(String text) => {'transformedLabel': text};
    _Json picture(String name, [int? width]) => {
      'url': 'https://i.example/$name',
      'width': width,
    };
    _Json people(List<String> names) => {
      'items': [
        for (final name in names)
          {
            'uri': 'spotify:artist:${id(9)}',
            'profile': {'name': name},
          },
      ],
    };
    _Json holds(String type, _Json data) => {
      'content': {
        '__typename': '${type}ResponseWrapper',
        'data': {'__typename': type, ...data},
      },
    };
    _Json section(String type, Object? title, List<Object> items) => {
      'uri': 'spotify:section:x',
      'data': {'__typename': type, 'title': title},
      'sectionItems': {'items': items, 'totalCount': items.length},
    };
    final album = holds('Album', {
      'uri': 'spotify:album:${id(1)}',
      'name': 'Blue',
      'artists': people(['Ann', 'Bob']),
      'coverArt': {
        'sources': [picture('small', 64), picture('large', 640)],
      },
    });
    final mix = holds('Playlist', {
      'uri': 'spotify:playlist:${id(2)}',
      'name': 'Daily Mix',
      'description': '<a href="spotify:x">Ann</a> &amp; Bob',
      'ownerV2': {
        'data': {'name': 'Spotify'},
      },
      'images': {
        'items': [
          {
            'sources': [picture('mix')],
          },
        ],
      },
    });
    final artist = holds('Artist', {
      'uri': 'spotify:artist:${id(3)}',
      'profile': {'name': 'Ann'},
      'visuals': {
        'avatarImage': {
          'sources': [picture('ann', 300)],
        },
      },
    });
    final podcast = holds('Podcast', {
      'uri': 'spotify:show:${id(4)}',
      'name': 'Talk',
    });
    _Json home(List<Object> sections, [List<Object> chips = const []]) => {
      'data': {
        'home': {
          'greeting': label('Good evening'),
          'homeChips': chips,
          'sectionContainer': {
            'sections': {'items': sections},
          },
        },
      },
    };

    test('Home has the music of its shelves and nothing else', () async {
      final asked = <_Json>[];
      final feeds = client((name, variables, _) {
        expect(name, 'home');
        asked.add(variables);
        return home(
          [
            section('HomeShortsSectionData', null, [
              holds('PseudoPlaylist', {
                'uri': 'spotify:collection:tracks',
                'name': 'Liked Songs',
              }),
              album,
              podcast,
            ]),
            section('HomePromotionalSectionData', label('Tickets'), [album]),
            section('HomeGenericSectionData', label('Made For You'), [
              mix,
              artist,
              {
                'content': {'__typename': 'NotFound'},
              },
            ]),
            section('HomeGenericSectionData', {'text': 'Shows'}, [podcast]),
          ],
          [
            {
              'id': 'music-chip',
              'label': label('Music'),
              'subChips': [
                {'id': 'following-chip', 'label': label('Following')},
              ],
            },
            {'id': 'podcasts-chip', 'label': label('Podcasts')},
          ],
        );
      }).feeds;
      final feed = await feeds.read(ServicePage.home);
      expect(_lines(feed), [
        'Good evening: playlist Liked Songs, album Blue',
        'Made For You: playlist Daily Mix, artist Ann',
      ]);
      expect(feed.topics, [
        (id: 'music-chip', name: 'Music'),
        (id: 'following-chip', name: 'Following'),
      ]);
      expect(feed.rest, isNull);
      final [liked, blue] = feed.shelves.first.tiles;
      expect(liked.id, 'spotify:playlist:${SpotifyClient.likedId}');
      expect(blue.id, 'spotify:album:${id(1)}');
      expect(blue.about, 'Ann, Bob');
      expect(blue.cover, 'https://i.example/large');
      expect(feed.shelves.last.tiles.first.about, 'Ann & Bob');
      expect(feed.shelves.last.tiles.last.cover, 'https://i.example/ann');

      await feeds.read(ServicePage.home, topic: 'music-chip');
      expect(
        [for (final variables in asked) variables['facet']],
        ['', 'music-chip'],
      );
    });

    test('what was played last comes by the day, in parts', () async {
      _Json played(String uri, String name, int day) => {
        'addedAt': {'year': 2026, 'month': 12, 'day': day},
        'entity': {
          '_uri': uri,
          'data': {
            '__typename': 'Entity',
            'uri': uri,
            'identityTrait': {
              'name': name,
              'contributors': {
                'items': [
                  {'name': 'Ann'},
                ],
              },
            },
            'visualIdentityTrait': {
              'squareCoverImage': {
                'image': {
                  'data': {
                    'sources': [picture(name, 300)],
                  },
                },
              },
            },
          },
        },
      };
      final all = [
        played('spotify:album:${id(1)}', 'Blue', 31),
        played('spotify:episode:${id(2)}', 'Talk', 31),
        played('spotify:playlist:${id(3)}', 'Mix', 30),
        played('spotify:track:${id(4)}', 'Song', 30),
        played('spotify:artist:${id(5)}', 'Ann', 29),
      ];
      final feeds = client((name, variables, _) {
        expect(name, 'recents');
        final from = variables['offset']! as int;
        final next = from + 3;
        return {
          'data': {
            'lists': [
              {
                'items': {
                  'totalCount': all.length,
                  'pagingInfo': {'nextOffset': next < all.length ? next : null},
                  'items': all.skip(from).take(3).toList(),
                },
              },
            ],
          },
        };
      }).feeds;
      final first = await feeds.read(ServicePage.recent);
      expect(first.rest, '3');
      final whole = first.followedBy(
        await feeds.read(ServicePage.recent, rest: first.rest),
      );
      expect(_lines(whole), [
        '2026-12-31: album Blue',
        '2026-12-30: playlist Mix, song Song',
        '2026-12-29: artist Ann',
      ]);
      expect(whole.rest, isNull);
      final song = whole.shelves[1].tiles.last.song!;
      expect(
        (song.id, song.artistName, song.coverUrl),
        ('spotify:track:${id(4)}', 'Ann', 'https://i.example/Song'),
      );
    });

    test('new releases and the most played', () async {
      final spans = <Object?>[];
      final feeds = client((name, variables, _) {
        if (name == 'queryWhatsNewFeed') {
          expect(variables['includedContentTypes'], ['ALBUM']);
          return {
            'data': {
              'whatsNewFeedItems': {
                'totalCount': 3,
                'items': [album, podcast],
              },
            },
          };
        }
        expect(name, 'userTopContent');
        spans.add((variables['topTracksInput']! as _Json)['timeRange']);
        return {
          'data': {
            'me': {
              'profile': {
                'topArtists': {
                  'items': [artist['content']],
                },
                'topTracks': {
                  'items': [
                    {
                      'data': {
                        'uri': 'spotify:track:${id(7)}',
                        'name': 'Song',
                        'artists': people(['Ann']),
                        'duration': {'totalMilliseconds': 100400},
                        'contentRating': {'label': 'EXPLICIT'},
                        'albumOfTrack': {
                          'name': 'Blue',
                          'coverArt': {
                            'sources': [picture('blue', 300)],
                          },
                        },
                      },
                    },
                  ],
                },
              },
            },
          },
        };
      }).feeds;
      final fresh = await feeds.read(ServicePage.releases);
      expect(_lines(fresh), [': album Blue']);
      expect(fresh.rest, '2');

      final most = await feeds.read(ServicePage.most);
      expect(_lines(most), [': artist Ann', ': song Song']);
      final song = most.shelves.last.tiles.single.song!;
      expect(
        (song.duration, song.albumName, song.explicit, song.coverUrl),
        (100, 'Blue', true, 'https://i.example/blue'),
      );
      expect(most.topics, hasLength(3));
      await feeds.read(ServicePage.most, topic: most.topics.last.id);
      expect(spans, ['SHORT_TERM', 'LONG_TERM']);
    });

    test('a question Spotify forgot is read anew from its web player', () async {
      final hash = 'c' * 64;
      final asked = <String>[];
      final feeds = client(
        (name, _, used) {
          asked.add(used);
          return used == hash
              ? home([
                  section('HomeGenericSectionData', label('For you'), [album]),
                ])
              : {
                  'errors': [
                    {'message': 'PersistedQueryNotFound'},
                  ],
                };
        },
        other: (request) => switch (request.url.toString()) {
          'https://open.spotify.com/' =>
            '<script src="https://open.spotifycdn.com/cdn/build/web-player/'
                'vendor~web-player.1a.js"></script>'
                '<script src="https://open.spotifycdn.com/cdn/build/'
                'web-player/web-player.2b.js"></script>',
          'https://open.spotifycdn.com/cdn/build/web-player/web-player.2b.js' =>
            'a=new i.l("home","query","$hash",null),'
                'b=new i.l("other","query","${'d' * 64}",null)',
          _ => null,
        },
      ).feeds;
      expect(_lines(await feeds.read(ServicePage.home)), [
        'For you: album Blue',
      ]);
      expect(asked, hasLength(2));
      // It stays known.
      await feeds.read(ServicePage.home);
      expect(asked.skip(1), [hash, hash]);
      // One the web player does not name fails, and is not asked for twice.
      asked.clear();
      await expectLater(
        feeds.read(ServicePage.recent),
        throwsA(isA<ServiceException>()),
      );
      expect(asked, hasLength(1));
    });

    test('an album and a playlist outside the library have songs', () async {
      final paths = <String>[];
      final spotify = client(
        (_, _, _) => fail('No page is asked for'),
        other: (request) {
          paths.add(request.url.path);
          return 404;
        },
      );
      const kept = ServiceAlbum(
        id: 'spotify:album:a',
        name: 'A',
        artist: 'Ann',
        tracks: [
          Track(
            id: 'x',
            name: 'X',
            artistName: 'Ann',
            albumName: '',
            duration: 1,
          ),
        ],
      );
      expect(await spotify.withSongs([kept]), [kept]);
      expect(paths, isEmpty);
      final other = ServiceAlbum(
        id: 'spotify:album:${id(1)}',
        name: 'B',
        artist: 'Bob',
      );
      expect(await spotify.withSongs([other]), [other]);
      expect(paths, isNotEmpty);
    });

    test('Blends are made, joined, renamed and left', () async {
      final asked = <String>[];
      final blends = client(
        (_, _, _) => fail('No page is asked for'),
        other: (request) {
          final path = request.url.path;
          asked.add('${request.method} $path ${request.body}'.trim());
          return switch (path.split('/').skip(3).join('/')) {
            'generate' => {
              'invite': 'https://open.spotify.com/blend/taste-match/abcdef12',
            },
            'view-invitation/abcdef12' => {
              'page_type': 'READY_TO_JOIN_EMPTY_BLEND',
              'title': 'Ann + You',
              'subtitle': 'Join',
              'recipient': {'username': 'ann', 'name': 'Ann'},
              'members': [
                {'username': 'ann', 'name': 'Ann'},
                {'username': 'bob', 'image_url': 'https://i.example/bob'},
              ],
            },
            'join/abcdef12' => {'playlist_uri': 'spotify:playlist:${id(5)}'},
            final String own when own == 'get-invitation/${id(5)}' => {
              'invitation_link': 'https://evil.example/blend',
              'members': [
                {'name': 'Ann'},
                {'name': ''},
              ],
            },
            final String own when own == 'data-stories/${id(5)}' => {
              'intro_story': {
                'title1': {'text': '87%'},
                'subtitle1': {'text': 'Taste match'},
              },
            },
            _ => '',
          };
        },
      ).blends;
      final link = await blends.invite();
      expect(blendInvitationIn('$link'), 'abcdef12');
      final invitation = await blends.invitation('abcdef12');
      expect(invitation.standing, BlendStanding.open);
      expect(invitation.members, [
        (name: 'Ann', picture: null),
        (name: 'bob', picture: 'https://i.example/bob'),
      ]);
      expect(await blends.join('abcdef12'), id(5));
      final group = await blends.group(id(5));
      expect(group.match, '87%\nTaste match');
      expect(group.members, [(name: 'Ann', picture: null)]);
      expect(group.link, isNull, reason: 'not a page of Spotify');
      await blends.rename(id(5), 'Us');
      await blends.leave(id(5));
      expect(asked.skip(asked.length - 2), [
        'PUT /blend-writer/v1/rename/${id(5)} {"name":"Us"}',
        'PUT /blend-invitation/v1/leave '
            '{"playlist_uri":"spotify:playlist:${id(5)}"}',
      ]);
    });

    test('only links of invitations and of Spotify count', () {
      expect(
        blendInvitationIn(
          ' https://open.spotify.com/blend/invitation/abcdef1234?si=1 ',
        ),
        'abcdef1234',
      );
      expect(
        blendInvitationIn('https://evil.example/blend/invitation/abcdef1234'),
        isNull,
      );
      expect(blendInvitationIn('abcdef1234'), isNull);
      final uri = 'spotify:album:${id(1)}';
      expect(spotifyUriIn(uri), uri);
      expect(
        spotifyUriIn('https://open.spotify.com/intl-de/album/${id(1)}?si=2'),
        uri,
      );
      expect(spotifyUriIn('https://evil.example/album/${id(1)}'), isNull);
      expect(spotifyUriIn('spotify:show:${id(1)}'), isNull);
      expect(spotifyUriIn(null), isNull);
    });
  });

  group('YouTube Music', () {
    _Json text(String text) => {
      'runs': [
        {'text': text},
      ],
    };
    _Json to(String id, String kind) => {
      'browseEndpoint': {
        'browseId': id,
        'browseEndpointContextSupportedConfigs': {
          'browseEndpointContextMusicConfig': {
            'pageType': 'MUSIC_PAGE_TYPE_$kind',
          },
        },
      },
    };
    _Json tile(Object to, String name, String about) => {
      'musicTwoRowItemRenderer': {
        'title': text(name),
        'subtitle': text(about),
        'navigationEndpoint': to,
      },
    };
    _Json shelf(String title, List<Object> tiles) => {
      'musicCarouselShelfRenderer': {
        'header': {
          'musicCarouselShelfBasicHeaderRenderer': {'title': text(title)},
        },
        'contents': tiles,
      },
    };
    _Json row(String id, String name) => {
      'musicResponsiveListItemRenderer': {
        'playlistItemData': {'videoId': id},
        'flexColumns': [
          for (final part in [name, 'Ann'])
            {
              'musicResponsiveListItemFlexColumnRenderer': {'text': text(part)},
            },
        ],
      },
    };
    const more = [
      {
        'nextContinuationData': {'continuation': 'next'},
      },
    ];

    ServiceHttp web(Object? Function(_Json body) answer) =>
        _web((request) => answer(jsonDecode(request.body) as _Json), log);
    YouTubeMusicClient client(Object? Function(_Json body) answer) =>
        YouTubeMusicClient(
          cookies: () async => 'SAPISID=key',
          web: web(answer),
        );

    test('Home has its shelves, its topics and what follows', () async {
      final feeds = client((body) {
        if (body['continuation'] == 'next') {
          return {
            'continuationContents': {
              'sectionListContinuation': {
                'contents': [
                  shelf('Later', [tile(to('MPREb_2', 'ALBUM'), 'Red', 'Bob')]),
                ],
              },
            },
          };
        }
        expect(body['browseId'], 'FEmusic_home');
        return {
          'contents': {
            'sectionListRenderer': {
              'header': {
                'chipCloudRenderer': {
                  'chips': [
                    for (final name in ['Podcasts', 'Relax'])
                      {
                        'chipCloudChipRenderer': {
                          'text': text(name),
                          'navigationEndpoint': {
                            'browseEndpoint': {
                              'browseId': 'FEmusic_home',
                              'params': 'only-$name',
                            },
                          },
                        },
                      },
                  ],
                },
              },
              'contents': [
                shelf('Listen again', [
                  tile(to('MPREb_1', 'ALBUM'), 'Blue', 'Ann'),
                  tile(to('VLRDCLAK1', 'PLAYLIST'), 'Mix', 'Ann, Bob'),
                  tile(to('UCann', 'ARTIST'), 'Ann', '1M subscribers'),
                  tile(to('MPSPtalk', 'PODCAST_SHOW'), 'Talk', 'Cy'),
                  tile(
                    {
                      'watchEndpoint': {'videoId': 'abcdefghijk'},
                    },
                    'Song',
                    'Ann',
                  ),
                ]),
                shelf('Quick picks', [row('lmnopqrstuv', 'Other')]),
                shelf('Shows', [
                  tile(to('MPSPtalk', 'PODCAST_SHOW'), 'Talk', 'Cy'),
                ]),
              ],
              'continuations': more,
            },
          },
        };
      }).feeds;
      final feed = await feeds.read(ServicePage.home);
      expect(_lines(feed), [
        'Listen again: album Blue, playlist Mix, artist Ann, song Song',
        'Quick picks: song Other',
      ]);
      final tiles = feed.shelves.first.tiles;
      expect(
        [for (final tile in tiles) tile.id],
        [
          'youtube-music:album:MPREb_1',
          'youtube-music:playlist:RDCLAK1',
          'youtube-music:artist:UCann',
          'abcdefghijk',
        ],
      );
      expect(tiles.last.song!.source, 'youtube-music');
      expect(feed.topics, [(id: 'only-Relax', name: 'Relax')]);
      expect(feed.rest, 'next');
      final rest = await feeds.read(ServicePage.home, rest: feed.rest);
      expect(_lines(rest), ['Later: album Red']);
      expect(rest.rest, isNull);

      await feeds.read(ServicePage.home, topic: 'only-Relax');
      expect((jsonDecode(log.last.body) as _Json)['params'], 'only-Relax');
    });

    test('the history goes by the day the page names', () async {
      final feed = await client((body) {
        expect(body['browseId'], 'FEmusic_history');
        return {
          'contents': {
            'sectionListRenderer': {
              'contents': [
                for (final (day, id) in [
                  ('Today', 'abcdefghijk'),
                  ('Yesterday', 'lmnopqrstuv'),
                ])
                  {
                    'musicShelfRenderer': {
                      'title': text(day),
                      'contents': [row(id, 'Song')],
                    },
                  },
              ],
            },
          },
        };
      }).feeds.read(ServicePage.recent);
      expect(_lines(feed), ['Today: song Song', 'Yesterday: song Song']);
      expect(feed.shelves.every((shelf) => shelf.isSongs), isTrue);
    });
  });

  group('Apple Music', () {
    String part(Object json) =>
        base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
    final app =
        '${part({'alg': 'ES256'})}.'
        '${part({'iss': 'AMPWebPlay', 'exp': 4102444800})}.sig-1';

    AppleMusicClient client(Object? Function(Uri url) answer) =>
        AppleMusicClient(
          session: AppleMusicSession(user: 'user', app: app),
          onSession: (_) async {},
          web: _web(
            (request) => request.url.path == '/v1/me/storefront'
                ? {
                    'data': [
                      {'id': 'de'},
                    ],
                  }
                : answer(request.url),
            log,
          ),
        );
    _Json thing(
      String type,
      String id,
      String name, [
      _Json about = const {},
    ]) => {
      'id': id,
      'type': type,
      'attributes': {'name': name, ...about},
    };

    test('what Apple recommends, and what was played', () async {
      final feeds = client(
        (url) => switch (url.path) {
          '/v1/me/recommendations' => {
            'data': [
              {
                'id': '1',
                'type': 'personal-recommendation',
                'attributes': {
                  'title': {'stringForDisplay': 'Made for You'},
                },
                'relationships': {
                  'contents': {
                    'data': [
                      thing('playlists', 'pl.pm-1', 'Mix', {
                        'curatorName': 'Apple Music',
                      }),
                      thing('stations', 'ra.1', 'Station'),
                      thing('albums', '12', 'Blue', {'artistName': 'Ann'}),
                    ],
                  },
                },
              },
              {
                'id': '2',
                'relationships': {
                  'contents': {
                    'data': [thing('stations', 'ra.2', 'Station')],
                  },
                },
              },
            ],
          },
          '/v1/me/recent/played' => {
            'data': [
              for (var i = 0; i < 10; i++)
                thing('library-albums', 'l.$i', 'Album $i'),
            ],
            'next':
                '/v1/me/recent/played?offset='
                '${int.parse(url.queryParameters['offset'] ?? '0') + 10}',
          },
          '/v1/me/recent/played/tracks' => {
            'data': [
              thing('songs', '77', 'Song', {
                'artistName': 'Ann',
                'isrc': 'USAAA0000001',
                'durationInMillis': 100000,
                'playParams': {'id': '77', 'kind': 'song'},
              }),
            ],
          },
          _ => null,
        },
      ).feeds;
      final home = await feeds.read(ServicePage.home);
      expect(_lines(home), ['Made for You: playlist Mix, album Blue']);
      expect(
        [for (final tile in home.shelves.single.tiles) (tile.id, tile.about)],
        [
          ('apple-music:playlist:pl.pm-1', 'Apple Music'),
          ('apple-music:album:12', 'Ann'),
        ],
      );
      log.clear();
      final recent = await feeds.read(ServicePage.recent);
      expect(recent.shelves.first.tiles, hasLength(30));
      expect(
        [for (final request in log) request.url.queryParameters['offset']],
        [null, '10', '20', null],
        reason: 'no more than are shown',
      );
      final song = recent.shelves.last.tiles.single.song!;
      expect(
        (song.id, song.isrc, song.externalUrl),
        ('apple-music:77', 'USAAA0000001', 'https://music.apple.com/song/77'),
      );
    });

    test('things outside the library are read from the shop', () async {
      final paths = <String>[];
      final apple = client((url) {
        paths.add(url.path);
        return {
          'data': [
            thing('songs', '77', 'Song', {'artistName': 'Ann'}),
          ],
        };
      });
      final album = ServiceAlbum(
        id: 'apple-music:album:12',
        name: 'Blue',
        artist: 'Ann',
      );
      final read = await apple.withSongs([album]);
      expect(read.single.tracks.single.name, 'Song');
      final songs = await apple.playlistTracks(
        const ServicePlaylist(id: 'pl.pm-1', name: 'Mix'),
      );
      expect(songs!.single.id, 'apple-music:77');
      await apple.playlistTracks(const ServicePlaylist(id: 'p.1', name: 'Own'));
      expect(paths.where((path) => path.endsWith('/tracks')), [
        '/v1/catalog/de/albums/12/tracks',
        '/v1/catalog/de/playlists/pl.pm-1/tracks',
        '/v1/me/library/playlists/p.1/tracks',
      ]);
    });
  });

  test('a page survives being kept', () {
    const song = Track(
      id: 'spotify:track:1',
      name: 'Song',
      artistName: 'Ann',
      albumName: 'Blue',
      duration: 100,
    );
    final feed = ServiceFeed(
      shelves: [
        ServiceShelf(
          title: 'For you',
          tiles: [
            ServiceTile.song(song),
            const ServiceTile(
              kind: ServiceTileKind.album,
              id: 'spotify:album:1',
              name: 'Blue',
              about: 'Ann',
              cover: 'https://i.example/blue',
            ),
          ],
        ),
        ServiceShelf(
          day: DateTime(2026, 12, 31),
          tiles: const [
            ServiceTile(
              kind: ServiceTileKind.artist,
              id: 'spotify:artist:1',
              name: 'Ann',
            ),
          ],
        ),
      ],
      topics: const [(id: 'a', name: 'A')],
      rest: '2',
    );
    final again = ServiceFeed.fromJson(
      jsonDecode(jsonEncode(feed.toJson())) as Map<String, dynamic>,
    );
    expect(jsonEncode(again.toJson()), jsonEncode(feed.toJson()));
    expect(_lines(again), _lines(feed));
    expect(again.shelves.first.tiles.first.song!.albumName, 'Blue');
  });
}
