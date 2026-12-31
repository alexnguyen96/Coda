import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/youtube_music_client.dart';
import 'package:mornye/utils/request_pace.dart';

import 'support/fake_player_page.dart';

typedef _Json = Map<String, Object?>;

/// The parts pages are made of.
_Json _text(List<Object> runs) => {
  'runs': [
    for (final run in runs) run is String ? {'text': run} : run,
  ],
};

_Json _goesTo(String id, String kind) => {
  'browseEndpoint': {
    'browseId': id,
    'browseEndpointContextSupportedConfigs': {
      'browseEndpointContextMusicConfig': {'pageType': 'MUSIC_PAGE_TYPE_$kind'},
    },
  },
};

_Json _link(String text, String id, String kind) => {
  'text': text,
  'navigationEndpoint': _goesTo(id, kind),
};

const _dot = ' \u2022 ';

_Json _picture(String name) => {
  'musicThumbnailRenderer': {
    'thumbnail': {
      'thumbnails': [
        {
          'url': 'https://lh3.googleusercontent.com/$name=w60-h60-l90',
          'width': 60,
        },
        {
          'url': 'https://lh3.googleusercontent.com/$name=w226-h226-l90',
          'width': 226,
        },
      ],
    },
  },
};

_Json _song(
  String id,
  String name, {
  List<Object>? by,
  List<Object> on = const [],
  String length = '3:05',
  String kind = 'ATV',
  bool gone = false,
  String? place,
}) => {
  'musicResponsiveListItemRenderer': {
    if (!gone) 'playlistItemData': {'videoId': id, 'playlistSetVideoId': 'set'},
    'thumbnail': _picture(id),
    if (place != null) 'index': _text([place]),
    'flexColumns': [
      for (final (index, column) in [
        [
          {
            'text': name,
            if (!gone)
              'navigationEndpoint': {
                'watchEndpoint': {
                  'videoId': id,
                  'watchEndpointMusicSupportedConfigs': {
                    'watchEndpointMusicConfig': {
                      'musicVideoType': 'MUSIC_VIDEO_TYPE_$kind',
                    },
                  },
                },
              },
          },
        ],
        by ??
            [
              _link('Ann', 'UCann', 'ARTIST'),
              ' & ',
              _link('Bob', 'UCbob', 'ARTIST'),
            ],
        on,
      ].indexed)
        if (index < 2 || column.isNotEmpty)
          {
            'musicResponsiveListItemFlexColumnRenderer': {
              'text': _text(column.cast()),
            },
          },
    ],
    'fixedColumns': [
      {
        'musicResponsiveListItemFixedColumnRenderer': {
          'text': _text([length]),
        },
      },
    ],
  },
};

_Json _more(String token) => {
  'continuationItemRenderer': {
    'continuationEndpoint': {
      'continuationCommand': {'token': token},
    },
  },
};

_Json _tile(
  String id,
  String kind,
  String name,
  List<Object> about, {
  Object? menu,
}) => {
  'musicTwoRowItemRenderer': {
    'title': _text([name]),
    'subtitle': _text(about),
    'navigationEndpoint': _goesTo(id, kind),
    'thumbnailRenderer': _picture(id),
    'menu': ?menu,
  },
};

_Json _grid(List<Object> items, {String? rest}) => {
  'contents': {
    'gridRenderer': {
      'items': items,
      if (rest != null)
        'continuations': [
          {
            'nextContinuationData': {'continuation': rest},
          },
        ],
    },
  },
};

_Json _playlist(List<Object> rows, {String songs = '2 songs'}) => {
  'contents': {
    'header': {
      'musicResponsiveHeaderRenderer': {
        'title': _text(['Mix']),
        'secondSubtitle': _text([songs, _dot, '7 minutes']),
      },
    },
    'sectionListRenderer': {
      'contents': [
        {
          'musicPlaylistShelfRenderer': {'contents': rows},
        },
      ],
      // Leads to suggestions and not to the rest of the songs.
      'continuations': [
        {
          'nextContinuationData': {'continuation': 'suggestions'},
        },
      ],
    },
  },
};

const _empty = {
  'contents': {
    'itemSectionRenderer': {
      'contents': [
        {
          'messageRenderer': {'text': 'Nothing here yet'},
        },
      ],
    },
  },
};

final _failed = throwsA(
  isA<ServiceException>().having(
    (error) => error.problem,
    'problem',
    ServiceProblem.unexpected,
  ),
);

/// Records compare what they hold by `==`, which lists do not have.
Matcher _same((String, String, Object?) sent) =>
    isA<(String, Object?, Object?)>()
        .having((it) => (it.$1, it.$2), 'request', (sent.$1, sent.$2))
        .having((it) => it.$3, 'actions', sent.$3);

void main() {
  final asked = <http.Request>[];
  String? cookies;
  late Object? Function(String path, _Json body) answer;

  setUp(() {
    asked.clear();
    cookies = 'VISITOR=a; SAPISID=key/one; __Secure-3PAPISID=other';
  });

  YouTubeMusicClient client() => YouTubeMusicClient(
    cookies: () async => cookies,
    now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
    web: ServiceHttp(
      pace: RequestPace(Duration.zero),
      wait: (_) async {},
      client: MockClient((request) async {
        asked.add(request);
        final body = jsonDecode(request.body) as _Json;
        final given = answer(
          request.url.path.replaceFirst('/youtubei/v1/', ''),
          body,
        );
        return given is int
            ? http.Response('', given)
            : http.Response.bytes(utf8.encode(jsonEncode(given)), 200);
      }),
    ),
  );

  /// Answers the page or the rest called so.
  void pages(Map<String, Object?> known) =>
      answer = (path, body) =>
          known[body['browseId'] ?? body['continuation'] ?? path] ?? 404;

  group('the sign-in', () {
    test('signs a request as the page does, for this website alone', () async {
      pages({
        'account/account_menu': {
          'header': {
            'activeAccountHeaderRenderer': {
              'accountName': _text(['Ann']),
            },
          },
        },
      });
      expect(await client().account(), 'Ann');
      final request = asked.single;
      expect(request.url.host, 'music.youtube.com');
      expect(request.followRedirects, isFalse);
      expect(request.headers['cookie'], cookies);
      final hash = sha1.convert(
        utf8.encode('1700000000 key/one https://music.youtube.com'),
      );
      expect(request.headers['authorization'], 'SAPISIDHASH 1700000000_$hash');
    });

    test('that has run out is told, however the service says so', () async {
      final ranOut = throwsA(
        isA<ServiceException>().having(
          (error) => error.problem,
          'problem',
          ServiceProblem.signedOut,
        ),
      );
      answer = (_, _) => 401;
      await expectLater(client().playlists(), ranOut);
      // A guest gets a page as well, with nothing on it.
      answer = (_, _) => {
        'responseContext': {
          'serviceTrackingParams': [
            {
              'params': [
                {'key': 'logged_in', 'value': '0'},
              ],
            },
          ],
        },
        ..._empty,
      };
      await expectLater(client().playlists(), ranOut);
      asked.clear();
      for (final none in [null, '', 'VISITOR=a']) {
        cookies = none;
        await expectLater(client().account(), ranOut);
      }
      expect(asked, isEmpty);
    });

    test('is done once the page has it, and is forgotten with it', () async {
      final page = FakePlayerPage();
      final signIn = YouTubeMusicSignIn(page);
      expect(await signIn.done, isFalse);
      page.known.add('SAPISID');
      expect(await signIn.done, isTrue);
      await signIn.forget();
      expect(await signIn.done, isFalse);
      expect(YouTubeMusicSignIn.address.host, 'accounts.google.com');
      expect(
        YouTubeMusicSignIn.address.queryParameters['continue'],
        contains(Uri.encodeQueryComponent('https://music.youtube.com/')),
      );
    });

    test('counts as none where the phone has no web view', () async {
      expect(await YouTubeMusicSignIn(_NoWebView()).done, isFalse);
      await YouTubeMusicSignIn(_NoWebView()).forget();
    });
  });

  group('the library', () {
    test(
      'lists music playlists, with those to put songs into marked',
      () async {
        Object menu(String endpoint) => {
          'items': [
            {
              'navigationEndpoint': {
                endpoint: {'playlistId': 'PLown'},
              },
            },
          ],
        };
        pages({
          'FEmusic_liked_playlists': _grid([
            {
              'musicTwoRowItemRenderer': {
                'title': _text(['New playlist']),
                'navigationEndpoint': {
                  'createPlaylistEndpoint': const <String, Object>{},
                },
              },
            },
            _tile('VLLM', 'PLAYLIST', 'Liked Music', ['Auto playlist']),
            _tile('VLSE', 'PLAYLIST', 'Episodes for Later', ['Auto playlist']),
            _tile('VLRDPN', 'PLAYLIST', 'New Episodes', ['Auto playlist']),
            _tile('VLPLown', 'PLAYLIST', 'Mine', [
              'Ann',
              _dot,
              '1,012 songs',
            ], menu: menu('playlistEditorEndpoint')),
          ], rest: 'more'),
          'more': {
            'continuationContents': {
              'gridContinuation': {
                'items': [
                  _tile('VLPLother', 'PLAYLIST', 'Theirs', [
                    'Bob',
                    _dot,
                    '3 tracks',
                  ]),
                ],
              },
            },
          },
        });
        final playlists = await client().playlists();
        expect(
          [
            for (final it in playlists)
              (it.id, it.name, it.owner, it.count, it.editable),
          ],
          [
            ('LM', 'Liked Music', '', 0, false),
            ('PLown', 'Mine', 'Ann', 1012, true),
            ('PLother', 'Theirs', 'Bob', 3, false),
          ],
        );
        expect(
          playlists[1].cover,
          'https://lh3.googleusercontent.com/VLPLown=w544-h544-l90',
        );
      },
    );

    test('has the songs of a playlist in order, all parts of it', () async {
      pages({
        'VLPLone': _playlist([
          _song(
            'aaaaaaaaaaa',
            'One',
            on: [_link('Blue', 'MPREb_blue', 'ALBUM')],
          ),
          _song('bbbbbbbbbbb', 'Gone', gone: true),
          _song('ccccccccccc', 'Talk', kind: 'PODCAST_EPISODE'),
          _more('rest'),
        ]),
        'rest': {
          'onResponseReceivedActions': [
            {
              'appendContinuationItemsAction': {
                'continuationItems': [
                  _song('ddddddddddd', 'Two', by: ['Cat'], length: '1:01:01'),
                  _song('aaaaaaaaaaa', 'One'),
                ],
              },
            },
          ],
        },
      });
      final songs = await client().playlistTracks(
        const ServicePlaylist(id: 'PLone', name: 'Mix'),
      );
      expect(
        [for (final it in songs!) (it.id, it.name, it.artistName, it.duration)],
        [
          ('aaaaaaaaaaa', 'One', 'Ann, Bob', 185),
          ('ddddddddddd', 'Two', 'Cat', 3661),
          ('aaaaaaaaaaa', 'One', 'Ann, Bob', 185),
        ],
      );
      final first = songs.first;
      // The song the extension of the service finds, which plays it.
      expect(first.source, 'youtube-music');
      expect(
        (first.albumName, first.albumId, first.artistId),
        ('Blue', 'MPREb_blue', 'UCann'),
      );
      expect(asked, hasLength(2));
    });

    test('takes nothing for empty that it does not understand', () async {
      const playlist = ServicePlaylist(id: 'PLone', name: 'Mix');
      pages({'VLPLone': _playlist(const [], songs: '0 songs')});
      expect(await client().playlistTracks(playlist), isEmpty);
      pages({'VLPLone': _empty});
      expect(await client().playlistTracks(playlist), isEmpty);
      pages({});
      expect(await client().playlistTracks(playlist), isNull);

      pages({'VLPLone': _playlist(const [])});
      await expectLater(client().playlistTracks(playlist), _failed);
      pages({
        'VLPLone': _playlist([_song('aaaaaaaaaaa', 'One'), _more('rest')]),
        'rest': const {'other': true},
      });
      await expectLater(client().playlistTracks(playlist), _failed);
      pages({
        'FEmusic_liked_albums': const {'contents': <String, Object>{}},
      });
      await expectLater(client().albums().drain<void>(), _failed);
      pages({'FEmusic_liked_albums': _empty});
      expect((await client().albums().single).rows, isEmpty);
    });

    test('has albums and artists, in tiles or in rows', () async {
      pages({
        'FEmusic_liked_albums': _grid([
          _tile('MPREb_blue', 'ALBUM', 'Blue', [
            'Album',
            _dot,
            _link('Ann', 'UCann', 'ARTIST'),
            _dot,
            '2020',
          ]),
        ]),
        'FEmusic_library_corpus_artists': {
          'contents': {
            'musicShelfRenderer': {
              'contents': [
                {
                  'musicResponsiveListItemRenderer': {
                    'navigationEndpoint': _goesTo(
                      'MPLAUCann',
                      'LIBRARY_ARTIST',
                    ),
                    'thumbnail': _picture('ann'),
                    'flexColumns': [
                      for (final text in ['Ann', '12K subscribers'])
                        {
                          'musicResponsiveListItemFlexColumnRenderer': {
                            'text': _text([text]),
                          },
                        },
                    ],
                  },
                },
              ],
            },
          },
        },
      });
      final album = (await client().albums().single).rows.single;
      expect(
        (album.id, album.name, album.artist, album.year),
        ('youtube-music:album:MPREb_blue', 'Blue', 'Ann', '2020'),
      );
      final artist = (await client().artists().single).rows.single;
      expect((artist.id, artist.name), ('youtube-music:artist:UCann', 'Ann'));
      expect(artist.picture, isNotNull);
    });

    test('has the recordings of an album, not their videos', () async {
      _Json page(String? list) => {
        'contents': {
          'musicResponsiveHeaderRenderer': {
            'title': _text(['Blue']),
            'secondSubtitle': _text(['3 songs', _dot, '9 minutes']),
          },
          'musicShelfRenderer': {
            'contents': [
              _song('aaaaaaaaaaa', 'One', by: [], place: '1'),
              _song('vvvvvvvvvvv', 'Two', by: [], place: '2', kind: 'OMV'),
            ],
          },
        },
        if (list != null)
          'microformat': {
            'microformatDataRenderer': {
              'urlCanonical': 'https://music.youtube.com/playlist?list=$list',
            },
          },
      };
      pages({
        'MPREb_blue': page('OLAK5uy_blue'),
        'VLOLAK5uy_blue': _playlist([
          _song('aaaaaaaaaaa', 'One'),
          _song('bbbbbbbbbbb', 'Two', length: '4:00'),
        ]),
        'MPREb_red': page(null),
      });
      ServiceAlbum album(String id) => ServiceAlbum(
        id: 'youtube-music:album:$id',
        name: 'Blue',
        artist: 'Ann',
        year: '2020',
      );
      final read = await client().withSongs([
        album('MPREb_blue'),
        album('MPREb_gone'),
        album('MPREb_red'),
      ]);
      expect(read, hasLength(2));
      expect(
        [
          for (final it in read.first.tracks)
            (it.id, it.trackNumber, it.totalTracks, it.albumName, it.duration),
        ],
        [
          ('aaaaaaaaaaa', 1, 3, 'Blue', 185),
          ('bbbbbbbbbbb', 2, 3, 'Blue', 240),
        ],
      );
      expect(read.first.tracks.last.artistName, 'Ann, Bob');
      // Without such a list they stay. Whose album it is goes without saying
      // on its page.
      expect(read.last.tracks.last.id, 'vvvvvvvvvvv');
      expect(read.last.tracks.last.artistName, 'Ann');
    });
  });

  group('writing', () {
    Track wanted(String name, {String id = '1', String? source}) => Track(
      id: id,
      source: source,
      name: name,
      artistName: 'Ann',
      albumName: 'Blue',
      duration: 185,
    );

    test('finds a song by its name, and one of its own as it is', () async {
      answer = (_, body) => {
        'contents': {
          'musicShelfRenderer': {
            'contents': [
              if ('${body['query']}'.startsWith('One')) ...[
                _song('lllllllllll', 'One (Live)', length: '6:00'),
                _song('aaaaaaaaaaa', 'One'),
              ],
            ],
          },
        },
      };
      final found = await client().find([
        wanted('One'),
        wanted('Two', id: 'bbbbbbbbbbb', source: 'youtube-music'),
        wanted('Three', id: 'ccccccccccc'),
      ]);
      expect(found, ['aaaaaaaaaaa', 'bbbbbbbbbbb', null]);
      expect(asked, hasLength(2));
      // One it failed at does not count as one it does not have.
      answer = (_, _) => 400;
      await expectLater(client().find([wanted('One')]), _failed);
    });

    test('fills a new playlist, in parts', () async {
      final sent = <(String, _Json)>[];
      answer = (path, body) {
        sent.add((path, body));
        return path == 'playlist/create'
            ? {'playlistId': 'PLnew'}
            : {'status': 'STATUS_SUCCEEDED'};
      };
      await client().createPlaylist('Songs <3', [
        for (var i = 0; i < 60; i++) 'song$i',
      ]);
      expect(sent.map((it) => it.$1), [
        'playlist/create',
        'browse/edit_playlist',
        'browse/edit_playlist',
      ]);
      expect(sent.first.$2['title'], 'Songs 3');
      expect(sent.first.$2['privacyStatus'], 'PRIVATE');
      expect(sent.last.$2['playlistId'], 'PLnew');
      expect(sent.last.$2['actions'], hasLength(10));

      answer = (path, _) => {'status': 'STATUS_FAILED'};
      await expectLater(client().writer.addSongs('PLnew', ['a']), _failed);
      await expectLater(client().writer.makePlaylist('Mix'), _failed);
    });

    test('gives thumbs up in order and follows artists', () async {
      final sent = <String>[];
      answer = (path, body) {
        sent.add('$path ${body['target'] ?? body['channelIds']}');
        return const <String, Object?>{};
      };
      final writer = client().writer;
      await writer.addFavorites(['a', 'b']);
      await writer.addAlbums(['OLAK5uy_blue']);
      await writer.addArtists(['UCann']);
      expect(sent, [
        'like/like {videoId: a}',
        'like/like {videoId: b}',
        'like/like {playlistId: OLAK5uy_blue}',
        'subscription/subscribe [UCann]',
      ]);
    });

    test('tells of a song what its menu tells', () async {
      final sent = <(String, _Json)>[];
      _Json option(String id, String name, String holds) => {
        'playlistAddToOptionRenderer': {
          'playlistId': id,
          'title': _text([name]),
          'containsSelectedVideos': holds,
        },
      };
      _Json thumbs(String song, String status) => {
        'likeButtonRenderer': {
          'target': {'videoId': song},
          'likeStatus': status,
        },
      };
      answer = (path, body) {
        sent.add((path, body));
        return path == 'next'
            ? {
                'playerOverlays': [
                  thumbs('bbbbbbbbbbb', 'LIKE'),
                  thumbs('aaaaaaaaaaa', 'DISLIKE'),
                ],
              }
            : {
                'contents': [
                  {
                    'addToPlaylistRenderer': {
                      'playlists': [
                        option('LM', 'Liked Music', 'ALL'),
                        option('PLone', 'Road', 'ALL'),
                        option('PLtwo', 'Rain', 'NONE'),
                      ],
                    },
                  },
                ],
              };
      };
      final standing = await client().editor.standing('aaaaaaaaaaa');
      expect(standing.rating, SongRating.disliked);
      expect(standing.places, [
        (id: 'PLone', name: 'Road', holds: true),
        (id: 'PLtwo', name: 'Rain', holds: false),
      ]);
      expect(sent.map((it) => it.$1), ['next', 'playlist/get_add_to_playlist']);
      expect(sent.last.$2['videoIds'], ['aaaaaaaaaaa']);
      answer = (path, _) => path == 'next' ? {'a': 1} : {'b': 1};
      final unknown = await client().editor.standing('aaaaaaaaaaa');
      expect(unknown.rating, SongRating.none);
      expect(unknown.places, isEmpty);
    });

    test('changes thumbs and playlists', () async {
      final sent = <(String, _Json)>[];
      answer = (path, body) {
        sent.add((path, body));
        return {'status': 'STATUS_SUCCEEDED'};
      };
      final editor = client().editor;
      for (final rating in SongRating.values) {
        await editor.rate('aaaaaaaaaaa', rating);
      }
      expect(
        [for (final it in sent) '${it.$1} ${it.$2['target']}'],
        [
          'like/removelike {videoId: aaaaaaaaaaa}',
          'like/like {videoId: aaaaaaaaaaa}',
          'like/dislike {videoId: aaaaaaaaaaa}',
        ],
      );
      sent.clear();
      await editor.takeOut('PLone', 'aaaaaaaaaaa');
      await editor.renamePlaylist('PLone', '<Road> trip');
      await editor.deletePlaylist('PLone');
      expect(
        [for (final it in sent) (it.$1, it.$2['playlistId'], it.$2['actions'])],
        [
          (
            'browse/edit_playlist',
            'PLone',
            [
              {
                'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID',
                'removedVideoId': 'aaaaaaaaaaa',
              },
            ],
          ),
          (
            'browse/edit_playlist',
            'PLone',
            [
              {
                'action': 'ACTION_SET_PLAYLIST_NAME',
                'playlistName': 'Road trip',
              },
            ],
          ),
          ('playlist/delete', 'PLone', null),
        ].map(_same),
      );
      answer = (_, _) => {'status': 'STATUS_FAILED'};
      await expectLater(editor.takeOut('PLone', 'a'), _failed);
    });

    test('finds the edition of an album, and an artist', () async {
      _Json row(String id, String kind, String name, List<Object> about) => {
        'musicResponsiveListItemRenderer': {
          'navigationEndpoint': _goesTo(id, kind),
          'menu': {
            'likeEndpoint': {
              'target': {'playlistId': 'OLAK5uy_$id'},
            },
          },
          'flexColumns': [
            for (final text in [
              [name],
              about,
            ])
              {
                'musicResponsiveListItemFlexColumnRenderer': {
                  'text': _text(text.cast()),
                },
              },
          ],
        },
      };
      _Json page(int songs) => {
        'header': {
          'musicResponsiveHeaderRenderer': {
            'secondSubtitle': _text(['$songs songs']),
          },
        },
      };
      answer = (path, body) => switch (body['browseId']) {
        'MPREb_1' => page(10),
        'MPREb_2' => page(16),
        _ => {
          'contents': [
            row('MPREb_0', 'ALBUM', 'Blue', [
              'Album',
              _dot,
              'Bob',
              _dot,
              '2020',
            ]),
            row('MPREb_1', 'ALBUM', 'Blue', [
              'Album',
              _dot,
              'Ann',
              _dot,
              '2020',
            ]),
            row('MPREb_2', 'ALBUM', 'Blue (Deluxe Edition)', [
              'Album',
              _dot,
              'Ann',
              _dot,
              '2021',
            ]),
            row('MPREb_3', 'ALBUM', 'Blue', [
              'Album',
              _dot,
              'Ann',
              _dot,
              '2020',
            ]),
            row('UCann', 'ARTIST', 'Ann', ['Artist', _dot, '1.2M subscribers']),
          ],
        },
      };
      final writer = client().writer;
      const album = ServiceAlbum(
        id: 'x',
        name: 'Blue',
        artist: 'Ann',
        count: 10,
      );
      expect((await writer.findAlbum(album))?.id, 'OLAK5uy_MPREb_1');
      expect(await writer.findArtist('Ann'), 'UCann');
      expect(await writer.findArtist('Cat'), isNull);
    });
  });
}

class _NoWebView extends FakePlayerPage {
  @override
  Future<String?> cookies(String account, Uri site) async =>
      throw PlatformException(code: 'unavailable');

  @override
  Future<void> forget(String account, List<Uri> sites) async =>
      throw PlatformException(code: 'unavailable');
}
