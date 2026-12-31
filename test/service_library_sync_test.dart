import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_covers.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_library_sync.dart';
import 'package:mornye/services/library_collections_database.dart';
import 'package:mornye/services/service_library/service_account_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/request_pace.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Track _song(String id) => Track(
  id: 'spotify:track:$id',
  name: id,
  artistName: 'Ann',
  albumName: 'Blue',
  duration: 100,
);

/// A service that lists what a test puts in.
class _Service implements ServiceClient {
  final lists = <String, List<String>?>{};
  final names = <String, String>{};
  final revisions = <String, String>{};
  int reads = 0;
  bool breaks = false;

  /// The playlists it fails at, and for how many more times.
  final failing = <String, int>{};
  final asked = <String>[];
  bool albumsFail = false;

  @override
  int sideBySide = 1;

  @override
  ServiceWriter get writer => throw UnimplementedError();

  @override
  ServiceEditor get editor => throw UnimplementedError();

  @override
  ServiceFeeds? get feeds => null;

  /// Keeps the songs of a playlist back until it is completed.
  final gates = <String, Completer<void>>{};

  @override
  Future<String> account() async => 'Ann';

  @override
  Future<List<ServicePlaylist>> playlists() async => [
    for (final id in lists.keys)
      ServicePlaylist(id: id, name: names[id] ?? id, revision: revisions[id]),
  ];

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    reads++;
    asked.add(playlist.id);
    await gates[playlist.id]?.future;
    if (breaks) throw const ServiceException(ServiceProblem.offline);
    if (failing[playlist.id] case final times? when times > 0) {
      failing[playlist.id] = times - 1;
      throw const ServiceException(ServiceProblem.unexpected, 500);
    }
    return lists[playlist.id]?.map(_song).toList();
  }

  /// How many albums there are, in parts of a hundred.
  int albumCount = 1;

  /// Albums asked for their songs, and how many times that works.
  final askedAlbums = <String>[];
  int songsWork = 1000;

  int songsOnAlbum = 0;

  ServiceAlbum album(int number) => ServiceAlbum(
    id: 'spotify:album:$number',
    count: songsOnAlbum,
    name: number == 1 ? 'Blue' : 'Album $number',
    artist: 'Ann',
  );

  @override
  Stream<ServicePart<ServiceAlbum>> albums() async* {
    for (var from = 0; from < albumCount; from += 100) {
      yield (
        rows: [
          for (var i = from; i < albumCount && i < from + 100; i++)
            album(i + 1),
        ],
        total: albumCount,
      );
      if (albumsFail) {
        throw const ServiceException(ServiceProblem.unexpected, 504);
      }
    }
  }

  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async {
    askedAlbums.addAll(albums.map((album) => album.id));
    if (songsWork-- <= 0) {
      throw const ServiceException(ServiceProblem.busy, 429);
    }
    return [
      for (final album in albums)
        album.copyWith(tracks: [_song('from ${album.name}')]),
    ];
  }

  @override
  Stream<ServicePart<ServiceArtist>> artists() => Stream.value((
    rows: [
      ServiceArtist(
        id: 'spotify:artist:1',
        name: 'Ann',
        added: DateTime.utc(2025, 6),
      ),
    ],
    total: null,
  ));

  @override
  Future<List<String?>> find(List<Track> tracks) => throw UnimplementedError();

  @override
  Future<void> createPlaylist(String name, List<String> songs) =>
      throw UnimplementedError();

  @override
  void close() {}
}

/// The Library without the native code that makes pictures smaller.
class _Library extends LibraryCollectionsNotifier {
  _Library(Database db)
    : super(database: LibraryCollectionsDatabase.withDatabase(db));

  @override
  Future<void> setPlaylistCover(
    String playlistId,
    String sourceFilePath, {
    String? fileName,
  }) async {
    expect(File(sourceFilePath).existsSync(), isTrue);
    state = state.copyWith(
      playlists: [
        for (final row in state.playlists)
          row.id == playlistId
              ? row.copyWith(
                  coverImagePath: () => '/covers/${fileName ?? playlistId}.jpg',
                )
              : row,
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late Directory folder;
  late ProviderContainer container;

  LibraryCollectionsNotifier library() =>
      container.read(libraryCollectionsProvider.notifier);
  UserPlaylistCollection? playlist(String id) => container
      .read(libraryCollectionsProvider)
      .playlistById(LibraryService.spotify.localPlaylistId(id));
  List<String> songs(String id) => [
    for (final entry in playlist(id)!.tracks) entry.track.name,
  ];

  /// The covers asked for, as a name and the picture that colors it.
  late List<(String, String?)> drawn;
  var draws = false;

  ProviderContainer openLibrary([ServiceHttp Function()? web]) =>
      ProviderContainer(
        overrides: [
          libraryCollectionsProvider.overrideWith(() => _Library(db)),
          serviceAccountStoreProvider.overrideWithValue(
            ServiceAccountStore(directory: () async => folder),
          ),
          if (web != null) serviceHttpProvider.overrideWithValue(web),
          serviceWaitProvider.overrideWithValue((_) async {}),
          servicePlaylistCoverProvider.overrideWithValue((name, art) async {
            if (!draws) return null;
            drawn.add((name, art));
            final file = File('${folder.path}/drawn${drawn.length}.png');
            return file.writeAsBytes(const [1]);
          }),
        ],
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    folder = await Directory.systemTemp.createTemp('coda_service');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => folder.path,
        );
    db = await LibraryCollectionsDatabase.openWithFactory(
      databaseFactoryFfi,
      inMemoryDatabasePath,
    );
    drawn = [];
    draws = false;
    container = openLibrary();
  });
  tearDown(() async {
    container.dispose();
    await db.close();
    // The account may still be putting away what it read last.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await folder.delete(recursive: true);
  });

  group('a sync', () {
    late _Service service;
    var kept = ServiceLibrary.empty;
    var time = DateTime(2026);

    setUp(() {
      service = _Service();
      kept = ServiceLibrary.empty;
      time = DateTime(2026);
    });

    /// How far each step came, and what there was of albums then.
    final steps = <(ServiceStep, int, int, int)>[];

    Future<void> sync({bool again = false}) async {
      steps.clear();
      await ServiceLibrarySync(
        service: LibraryService.spotify,
        client: service,
        collections: library(),
        playlistById: (id) =>
            container.read(libraryCollectionsProvider).playlistById(id),
        fetchPicture: (_) async => null,
        now: () => time,
        onProgress: (step, done, total) =>
            steps.add((step, done, total, kept.albums.length)),
      ).run(
        kept,
        again: again,
        // What is stored between two syncs has been through JSON.
        (library) => kept = ServiceLibrary.fromJson(
          jsonDecode(jsonEncode(library)) as Map<String, dynamic>,
        ),
      );
    }

    test('makes the playlists in the order of the service', () async {
      service.lists.addAll({
        'one': ['a', 'b', 'a'],
        'two': ['c'],
      });
      await sync();
      expect(
        [
          for (final row
              in container.read(libraryCollectionsProvider).playlists)
            row.name,
        ],
        ['one', 'two'],
      );
      expect(songs('one'), ['a', 'b', 'a']);
      expect(kept.albums.single.name, 'Blue');
      expect(kept.artists.single.name, 'Ann');
      expect(kept.artists.single.added, DateTime.utc(2025, 6));
      expect(kept.albums.single.added, isNull);
      expect(kept.syncedAt, DateTime(2026));
    });

    test('does nothing twice', () async {
      service.lists['one'] = ['a', 'b'];
      await sync();
      final before = playlist('one')!.updatedAt;
      await sync();
      expect(playlist('one')!.updatedAt, before);
      expect(
        container.read(libraryCollectionsProvider).playlists,
        hasLength(1),
      );
    });

    test('reads the songs of a playlist only when it has changed', () async {
      service.lists['one'] = ['a'];
      service.revisions['one'] = '1';
      await sync();
      await sync();
      expect(service.reads, 1);
      service
        ..lists['one'] = ['b', 'a']
        ..revisions['one'] = '2';
      await sync();
      expect(service.reads, 2);
      expect(songs('one'), ['b', 'a']);
    });

    test('leaves alone what the person changed here', () async {
      service.lists['one'] = ['a', 'b', 'c'];
      await sync();
      final id = playlist('one')!.id;
      await library().addTrackToPlaylist(id, _song('mine'));
      await library().removeTracksFromPlaylist(id, [
        trackCollectionKey(_song('b')),
      ]);
      await library().renamePlaylist(id, 'My name');
      service
        ..lists['one'] = ['d', 'a', 'b', 'c']
        ..names['one'] = 'Their name';
      await sync();
      expect(playlist('one')!.name, 'My name');
      expect(songs('one'), ['d', 'a', 'c', 'mine']);
      await sync();
      expect(songs('one'), ['d', 'a', 'c', 'mine']);
    });

    test('takes over a new name', () async {
      service.lists['one'] = ['a'];
      await sync();
      service.names['one'] = 'Uno';
      await sync();
      expect(playlist('one')!.name, 'Uno');
    });

    test('a playlist deleted here stays away', () async {
      service.lists['one'] = ['a'];
      await sync();
      await library().deletePlaylists([playlist('one')!.id]);
      await sync();
      await sync();
      expect(playlist('one'), isNull);
      expect(kept.playlists.single.link, PlaylistLink.removed);
    });

    test('a playlist deleted there goes, one with own songs stays', () async {
      service.lists.addAll({
        'one': ['a'],
        'two': ['b'],
        'three': ['c'],
      });
      await sync();
      await library().addTrackToPlaylist(playlist('two')!.id, _song('mine'));
      service.lists
        ..remove('one')
        ..remove('two');
      await sync();
      expect(playlist('one'), isNull);
      expect(songs('two'), ['b', 'mine']);
      expect(kept.playlists.single.id, 'three');
    });

    test('an empty answer deletes nothing', () async {
      service.lists['one'] = ['a'];
      await sync();
      service.lists.clear();
      await sync();
      expect(songs('one'), ['a']);
      expect(kept.playlists, hasLength(1));
    });

    test('one that breaks off goes on without a second copy', () async {
      service.lists.addAll({
        'one': ['a'],
        'two': ['b'],
      });
      service.breaks = true;
      await expectLater(sync(), throwsA(isA<ServiceException>()));
      service.breaks = false;
      await sync();
      // As when the app was closed before anything was kept.
      kept = ServiceLibrary.empty;
      await sync();
      expect(
        container.read(libraryCollectionsProvider).playlists,
        hasLength(2),
      );
      expect(songs('one'), ['a']);
    });

    test('a playlist the service fails at does not stop the rest', () async {
      service.lists.addAll({
        'one': ['a'],
        'two': ['b'],
        'three': ['c'],
      });
      service.failing.addAll({'two': 2, 'three': 1});
      await sync();
      // One worked when it was asked for once more at the end.
      expect(songs('three'), ['c']);
      expect(songs('one'), ['a']);
      expect(playlist('two'), isNull);
      expect(kept.playlists.map((row) => row.link), [
        PlaylistLink.followed,
        PlaylistLink.unread,
        PlaylistLink.followed,
      ]);
      expect(kept.unread, 1);
      expect(kept.albums, hasLength(1));
      expect(kept.syncedAt, time);

      // Another try asks for that one only.
      service.asked.clear();
      time = time.add(const Duration(minutes: 5));
      await sync(again: true);
      expect(service.asked, ['two']);
      expect(songs('two'), ['b']);
      expect(kept.unread, 0);

      // One read before keeps its songs when the service fails at it.
      service.failing['one'] = 2;
      service.lists['one'] = [];
      await sync();
      expect(songs('one'), ['a']);
      expect(kept.unread, 0);
    });

    test('reads again what the person changed at the service', () async {
      service
        ..lists.addAll({
          'one': ['a'],
          'two': ['b'],
        })
        ..revisions.addAll({'one': '1', 'two': '1'});
      await sync();
      service
        ..asked.clear()
        ..lists['one'] = ['a', 'c'];
      kept = kept.outdated({'one'});
      await sync(again: true);
      expect(service.asked, ['one']);
      expect(songs('one'), ['a', 'c']);
    });

    test('goes on where it broke off, and reads all of it later', () async {
      service.lists.addAll({
        for (var i = 0; i < 30; i++) 'p$i': ['s$i'],
      });
      // The last one is read first.
      service.failing.addAll({for (var i = 0; i < 12; i++) 'p$i': 99});
      await expectLater(sync(), throwsA(isA<ServiceException>()));
      expect(kept.syncedAt, isNull);
      expect(songs('p29'), ['s29']);

      service.asked.clear();
      time = time.add(const Duration(hours: 1));
      await sync();
      expect(service.asked, isNot(contains('p29')));
      expect(service.asked.toSet(), hasLength(12));
      // Those the service never gives are named, and nothing waits for them.
      expect(kept.playlists, hasLength(30));
      expect(kept.unread, 12);
      expect(kept.artists, hasLength(1));
      expect(kept.syncedAt, time);

      service.asked.clear();
      service.failing.clear();
      time = time.add(const Duration(minutes: 1));
      await sync();
      expect(service.asked, hasLength(30));
      expect(kept.unread, 0);
      expect(songs('p0'), ['s0']);
    });

    test('albums that fail leave the artists, and are said', () async {
      service.lists['one'] = ['a'];
      service.albumsFail = true;
      await expectLater(
        sync(),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.status,
            'status',
            504,
          ),
        ),
      );
      expect(kept.artists, hasLength(1));
      // The playlists too, and the albums that came before.
      expect(songs('one'), ['a']);
      expect(kept.albums, hasLength(1));
      expect(kept.syncedAt, isNull);
      service.albumsFail = false;
      service.asked.clear();
      await sync();
      expect(service.asked, isEmpty);
      expect(kept.albums, hasLength(1));
      expect(kept.syncedAt, time);
    });

    test('albums and artists are there before any songs', () async {
      service
        ..lists['one'] = ['a']
        ..albumCount = 230;
      await sync();
      expect(steps.toSet().toList(), [
        (ServiceStep.playlists, 0, 1, 0),
        (ServiceStep.albums, 100, 230, 0),
        (ServiceStep.albums, 200, 230, 100),
        (ServiceStep.albums, 230, 230, 200),
        (ServiceStep.artists, 1, 0, 230),
        (ServiceStep.playlists, 0, 1, 230),
        (ServiceStep.playlists, 1, 1, 230),
        for (var done = 0; done < 230; done += 25)
          (ServiceStep.albumSongs, done, 230, 230),
      ]);
      expect(kept.albums.every((album) => album.tracks.length == 1), isTrue);
    });

    test('an album with as many songs as before keeps them a week', () async {
      service.songsOnAlbum = 1;
      await sync();
      service.askedAlbums.clear();
      time = time.add(const Duration(days: 1));
      await sync();
      expect(service.askedAlbums, isEmpty);
      expect(kept.albums.single.tracks, hasLength(1));

      time = time.add(const Duration(days: 6));
      await sync();
      expect(service.askedAlbums, hasLength(1));

      service
        ..askedAlbums.clear()
        ..songsOnAlbum = 2;
      time = time.add(const Duration(days: 1));
      await sync();
      expect(service.askedAlbums, hasLength(1));
    });

    test('asks for playlists ahead, and makes them in their order', () async {
      service
        ..sideBySide = 3
        ..lists.addAll({
          for (final id in ['a', 'b', 'c', 'd', 'e', 'f']) id: ['song $id'],
        })
        ..gates['f'] = Completer()
        ..failing['e'] = 1;
      // It opens from a file, which takes a while of its own.
      await container
          .read(libraryCollectionsProvider.notifier)
          .ensureReadable();
      final syncing = sync();
      await pumpEventQueue();
      // The last one is made first, so the others wait for it.
      expect(service.asked, ['f', 'e', 'd']);
      service.gates['f']!.complete();
      await syncing;
      // The one that failed is asked for once more at the end.
      expect(service.asked, ['f', 'e', 'd', 'c', 'b', 'a', 'e']);
      expect(
        [
          for (final row
              in container.read(libraryCollectionsProvider).playlists)
            row.name,
        ],
        // It is made last, so it is the newest.
        ['e', 'a', 'b', 'c', 'd', 'f'],
      );
      expect(songs('e'), ['song e']);
      expect(kept.unread, 0);

      // Of those that did not change none is asked for ahead either.
      service
        ..revisions.addAll({for (final id in service.lists.keys) id: '1'})
        ..failing.clear();
      await sync();
      service.asked.clear();
      service.revisions['b'] = '2';
      await sync();
      expect(service.asked, ['b']);
    });

    test('goes on with the songs of albums where it broke off', () async {
      service
        ..albumCount = 60
        ..songsWork = 1;
      await expectLater(sync(), throwsA(isA<ServiceException>()));
      expect(kept.albums, hasLength(60));
      expect(kept.artists, hasLength(1));
      expect(kept.syncedAt, isNull);

      service
        ..askedAlbums.clear()
        ..songsWork = 1000;
      time = time.add(const Duration(minutes: 5));
      await sync();
      expect(service.askedAlbums, hasLength(35));
      expect(kept.syncedAt, time);

      // The next one reads them all again, and shows the old ones meanwhile.
      service
        ..askedAlbums.clear()
        ..albumCount = 59
        ..songsWork = 0;
      time = time.add(const Duration(days: 1));
      await expectLater(sync(), throwsA(isA<ServiceException>()));
      expect(service.askedAlbums, hasLength(25));
      expect(kept.albums, hasLength(59));
      expect(kept.albums.every((album) => album.tracks.length == 1), isTrue);
    });

    test('a playlist whose songs are kept back is named, not made', () async {
      service.lists['one'] = null;
      await sync();
      expect(playlist('one'), isNull);
      expect(kept.playlists.single.link, PlaylistLink.withheld);
      service.lists['one'] = ['a'];
      await sync();
      expect(songs('one'), ['a']);
    });

    test('a Library that cannot be read has no playlists deleted', () async {
      service.lists['one'] = ['a'];
      await sync();
      final whole = db;
      final before = jsonEncode(kept);
      container.dispose();
      db = await LibraryCollectionsDatabase.openWithFactory(
        databaseFactoryFfiNoIsolate,
        '${folder.path}/broken.db',
      );
      await db.close();
      container = openLibrary();
      await expectLater(sync(), throwsStateError);
      expect(jsonEncode(kept), before);

      container.dispose();
      db = whole;
      container = openLibrary();
      await sync();
      expect(songs('one'), ['a']);
      expect(kept.playlists.single.link, PlaylistLink.followed);
    });

    test('holds on after the Library was opened anew', () async {
      service.lists['one'] = ['a', 'b'];
      await sync();
      container.dispose();
      container = openLibrary();
      service.lists['one'] = ['b'];
      await sync();
      expect(songs('one'), ['b']);
    });
  });

  group('the account', () {
    const service = LibraryService.appleMusic;
    const token = 'AuserToken+with/letters=and0123456789and0123456789';
    late int status;
    late bool songsGiven;

    /// The one Apple has for the playlist.
    String? picture;

    /// What Apple says of a second playlist, if there is one.
    Map<String, Object>? favourites;
    late Completer<void> gate;
    final asked = <String>[];

    final app = [
      for (final part in [
        {'alg': 'ES256'},
        {'iss': 'AMPWebPlay', 'exp': 4102444800},
      ])
        base64Url.encode(utf8.encode(jsonEncode(part))).replaceAll('=', ''),
      'sig',
    ].join('.');

    ServiceHttp web() => ServiceHttp(
      pace: RequestPace(Duration.zero),
      wait: (_) async {},
      client: MockClient((request) async {
        http.Response json(Object body) => http.Response(jsonEncode(body), 200);
        switch (request.url.path) {
          case '/road.jpg':
            return http.Response('x', 200);
          case '/us/search':
            return http.Response('/assets/index~a.js', 200);
          case '/assets/index~a.js':
            return http.Response('"$app"', 200);
        }
        if (status != 200) return http.Response('', status);
        asked.add(request.url.path);
        await gate.future;
        return switch (request.url.path) {
          '/v1/me/storefront' => json({
            'data': [
              {'id': 'de'},
            ],
          }),
          '/v1/me/library/playlists' => json({
            'data': [
              if (favourites case final marks?)
                {
                  'id': 'p.2',
                  'attributes': {'name': 'Favourite Songs', ...marks},
                },
              {
                'id': 'p.1',
                'attributes': {
                  'name': 'Road',
                  if (picture != null) 'artwork': {'url': picture},
                },
              },
            ],
          }),
          '/v1/me/library/playlists/p.1/tracks' ||
          '/v1/me/library/albums/l.1/tracks' ||
          '/v1/me/library/albums/l.9/tracks' when songsGiven => json({
            'data': [
              {
                'id': 'i.1',
                'attributes': {
                  'name': 'Song',
                  'artistName': 'Ann',
                  'artwork': {'url': 'https://a.mzstatic.com/{w}x{h}.jpg'},
                },
              },
            ],
          }),
          '/v1/me/library/albums' => json({
            'data': [
              {
                'id': 'l.1',
                'attributes': {'name': 'Blue', 'artistName': 'Ann'},
              },
            ],
          }),
          _ => http.Response('', 404),
        };
      }),
    );

    ServiceLibraryNotifier account() =>
        container.read(serviceLibraryProvider(service).notifier);
    ServiceLibraryState state() =>
        container.read(serviceLibraryProvider(service));
    List<String> names() => [
      for (final row in container.read(libraryCollectionsProvider).playlists)
        row.name,
    ];

    setUp(() {
      status = 200;
      songsGiven = true;
      picture = null;
      favourites = null;
      gate = Completer()..complete();
      container.dispose();
      container = openLibrary(web);
    });

    test('signs in, reads the library and is still there later', () async {
      expect(
        await account().useMediaUserToken('media-user-token=$token;'),
        true,
      );
      expect(state().user, 'Apple Music');
      await account().sync();
      expect(state().syncing, isFalse);
      expect(state().problem, isNull);
      expect(names(), ['Road']);

      container.dispose();
      container = openLibrary(web);
      await account().refresh();
      expect(state().connected, isTrue);
      expect(state().library.playlists.single.name, 'Road');
    });

    test('the favourite songs of an earlier sync leave the Library', () async {
      favourites = {};
      await account().useMediaUserToken(token);
      await account().sync();
      expect(names(), unorderedEquals(['Road', 'Favourite Songs']));

      favourites = {
        'canDelete': false,
        'tags': ['favorited'],
      };
      await account().sync();
      expect(names(), ['Road']);
      expect(state().library.playlists.single.name, 'Road');
      expect(state().problem, isNull);
    });

    test('a refused token signs nobody in', () async {
      status = 403;
      expect(await account().useMediaUserToken(token), isFalse);
      expect(state().connected, isFalse);
      expect(state().problem, ServiceProblem.signedOut);
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
    });

    test('a wrong token leaves the one before in place', () async {
      await account().useMediaUserToken(token);
      await account().sync();
      status = 403;
      expect(await account().useMediaUserToken(token), isFalse);
      expect(state().connected, isTrue);
      status = 200;
      await account().sync();
      expect(state().problem, isNull);
    });

    test('without a connection the library stays as it was', () async {
      await account().useMediaUserToken(token);
      await account().sync();
      status = 500;
      await account().sync();
      expect(state().problem, ServiceProblem.unexpected);
      expect(state().status, 500);
      expect(state().library.playlists, hasLength(1));
      expect(names(), ['Road']);
    });

    for (final remove in [false, true]) {
      test('signs out and forgets, removing playlists: $remove', () async {
        await account().useMediaUserToken(token);
        await account().sync();
        await account().signOut(removePlaylists: remove);
        expect(state().connected, isFalse);
        expect(state().library.isEmpty, isTrue);
        expect(await const FlutterSecureStorage().readAll(), isEmpty);
        expect(
          await const ServiceAccountStore().readLibrary(service),
          isA<ServiceLibrary>().having((l) => l.isEmpty, 'empty', isTrue),
        );
        expect(names(), remove ? isEmpty : ['Road']);
      });
    }

    test('signing out ends a sync under way', () async {
      await account().useMediaUserToken(token);
      await account().sync();
      gate = Completer();
      final sync = account().sync();
      await pumpEventQueue();
      expect(state().syncing, isTrue);
      await account().signOut(removePlaylists: false);
      gate.complete();
      await sync;
      expect(state().connected, isFalse);
      expect(state().syncing, isFalse);
      expect(state().library.isEmpty, isTrue);
    });

    test('an album without its songs has them read when opened', () async {
      songsGiven = false;
      await account().useMediaUserToken(token);
      await account().sync();
      const id = 'apple-music:album:l.1';
      expect(state().library.albums.single.tracks, isEmpty);
      expect((await account().album(id))!.tracks, isEmpty);
      songsGiven = true;
      expect((await account().album(id))!.tracks.single.name, 'Song');
      expect(state().library.albums.single.tracks, hasLength(1));
      expect(await account().album('apple-music:album:l.2'), isNull);

      // One the person came across is read too, and not put in the library.
      const met = ServiceAlbum(
        id: 'apple-music:album:l.9',
        name: 'Red',
        artist: 'Ann',
      );
      final read = await account().album(met.id, seen: met);
      expect(read!.tracks.single.name, 'Song');
      expect(state().library.albums.single.id, id);
    });

    group('a playlist without a picture there', () {
      const art = 'https://a.mzstatic.com/1000x1000.jpg';

      String? cover() => container
          .read(libraryCollectionsProvider)
          .playlistById(service.localPlaylistId('p.1'))
          ?.coverImagePath;

      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await pumpEventQueue();
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      }

      Future<void> start() async {
        draws = true;
        await account().useMediaUserToken(token);
        await account().sync();
        await settle();
      }

      test('gets one with its name, and another for a new name', () async {
        await start();
        expect(drawn, [('Road', art)]);
        final first = cover()!;
        expect(ServicePlaylistCovers.isDrawn(first), isTrue);
        expect(
          state().library.playlists.single.shownCover,
          ServicePlaylistCovers.mark,
        );
        // What it was drawn from is gone.
        expect(File('${folder.path}/drawn1.png').existsSync(), isFalse);

        await account().sync();
        await settle();
        expect(drawn, hasLength(1));

        await library().renamePlaylist(service.localPlaylistId('p.1'), 'Way');
        await settle();
        expect(drawn.last, ('Way', art));
        expect(cover(), isNot(first));
      });

      test('gets it later when there was no way to draw', () async {
        await account().useMediaUserToken(token);
        await account().sync();
        await settle();
        expect(cover(), isNull);
        expect(state().library.playlists.single.shownCover, isNull);
        await start();
        expect(cover(), isNotNull);
      });

      test('keeps what the person chose instead, or nothing', () async {
        await start();
        final id = service.localPlaylistId('p.1');
        await library().removePlaylistCover(id);
        await settle();
        await account().sync();
        await settle();
        expect(cover(), isNull);

        final own = await File('${folder.path}/own.jpg').writeAsBytes([1]);
        await library().setPlaylistCover(id, own.path);
        await library().renamePlaylist(id, 'Way');
        await settle();
        expect(cover(), '/covers/$id.jpg');
        expect(drawn, hasLength(1));
      });

      test('takes the one the service has later', () async {
        await start();
        picture = 'https://a.mzstatic.com/road.jpg';
        await account().sync();
        await settle();
        final id = service.localPlaylistId('p.1');
        expect(cover(), '/covers/${ServiceLibrarySync.coverName(id)}.jpg');
        expect(state().library.playlists.single.shownCover, picture);
        expect(drawn, hasLength(1));
      });
    });

    test('follows changes made at the service, once for all', () async {
      await account().useMediaUserToken(token);
      await account().sync();
      asked.clear();
      await Future.wait([account().reread('p.1'), account().reread('p.1')]);
      expect(asked.where((path) => path.endsWith('/p.1/tracks')), hasLength(1));
      expect(names(), ['Road']);
    });

    test('a deleted playlist can be brought back', () async {
      await account().useMediaUserToken(token);
      await account().sync();
      await library().deletePlaylists([service.localPlaylistId('p.1')]);
      await account().sync();
      expect(names(), isEmpty);
      await account().bringBack('p.1');
      expect(names(), ['Road']);
    });
  });

  group('Spotify signs in through the browser', () {
    late List<http.Request> log;
    late Uri page;

    /// What Spotify says to a code, one after the other.
    late List<Object> said;
    late int waits;
    Completer<void>? hold;

    setUp(() {
      log = [];
      said = [];
      waits = 0;
      container.dispose();
      container = ProviderContainer(
        overrides: [
          serviceWaitProvider.overrideWithValue((time) async {
            expect(time, Duration(seconds: waits < 2 ? 5 : 10));
            waits++;
            await hold?.future;
          }),
          libraryCollectionsProvider.overrideWith(
            () => LibraryCollectionsNotifier(
              database: LibraryCollectionsDatabase.withDatabase(db),
            ),
          ),
          serviceAccountStoreProvider.overrideWithValue(
            ServiceAccountStore(directory: () async => folder),
          ),
          serviceBrowserProvider.overrideWithValue((uri) async {
            page = uri;
            return true;
          }),
          serviceHttpProvider.overrideWithValue(
            () => ServiceHttp(
              pace: RequestPace(Duration.zero),
              wait: (_) async {},
              client: MockClient((request) async {
                log.add(request);
                if (request.url.path == '/oauth2/device/authorize') {
                  return http.Response(
                    jsonEncode({
                      'device_code': 'secret',
                      'user_code': 'ABCDEF',
                      'verification_uri': 'https://spotify.com/pair',
                      'verification_uri_complete':
                          'https://spotify.com/pair?code=ABCDEF',
                      'expires_in': 3599,
                      'interval': 5,
                    }),
                    200,
                  );
                }
                if (request.url.path == '/api/token' &&
                    request.bodyFields['device_code'] == 'secret') {
                  final answer = said.removeAt(0);
                  return http.Response(
                    jsonEncode(answer is String ? {'error': answer} : answer),
                    answer is String ? 400 : 200,
                  );
                }
                return http.Response(
                  jsonEncode(
                    request.url.host == 'accounts.spotify.com'
                        ? {
                            'access_token': 'access',
                            'refresh_token': 'refresh',
                            'expires_in': 3600,
                            'username': 'ann1',
                          }
                        : {
                            'display_name': 'Ann',
                            'name': 'Ann One',
                            'items': <Object>[],
                          },
                  ),
                  200,
                );
              }),
            ),
          ),
        ],
      );
    });

    const service = LibraryService.spotify;
    ServiceLibraryNotifier account() =>
        container.read(serviceLibraryProvider(service).notifier);
    ServiceLibraryState state() =>
        container.read(serviceLibraryProvider(service));

    Uri answer(Map<String, String> query) => Uri.parse(
      page.queryParameters['redirect_uri']!,
    ).replace(queryParameters: query);

    test('and takes only the answer it asked for', () async {
      await account().beginSpotify(
        clientId: 'c' * 32,
        farewell: 'Done',
        back: 'Back',
      );
      expect(state().waiting, isTrue);
      expect(page.host, 'accounts.spotify.com');
      expect(page.queryParameters['code_challenge_method'], 'S256');
      final asked = page.queryParameters['state']!;

      expect(
        await account().finishSpotify(answer({'code': 'x', 'state': 'other'})),
        isFalse,
      );
      expect(state().waiting, isTrue);

      expect(
        await account().finishSpotify(answer({'code': 'x', 'state': asked})),
        isTrue,
      );
      expect(state().user, 'Ann');
      expect(state().waiting, isFalse);
      final sent = log.first.bodyFields;
      expect(sent['code'], 'x');
      expect(sent['client_id'], 'c' * 32);
      expect(sent['code_verifier'], hasLength(greaterThan(42)));
      await account().sync();

      // A second time the code is nothing new.
      expect(
        await account().finishSpotify(answer({'code': 'x', 'state': asked})),
        isFalse,
      );
      expect(await account().spotifyApp(), 'c' * 32);
    });

    test('and comes back to a computer over its own door', () async {
      debugDesktopPlatformOverride = true;
      addTearDown(() => debugDesktopPlatformOverride = null);
      await account().beginSpotify(
        clientId: 'c' * 32,
        farewell: 'Done & over',
        back: 'Back',
      );
      final asked = page.queryParameters['state']!;
      Future<String> visit(String query) async {
        final socket = await Socket.connect('127.0.0.1', 43879);
        socket.write(
          'GET /spotify?$query HTTP/1.1\r\nHost: 127.0.0.1:43879\r\n'
          'Connection: close\r\n\r\n',
        );
        return utf8.decodeStream(socket);
      }

      expect(await visit('code=x&state=other'), startsWith('HTTP/1.1 404'));
      final said = await visit('code=x&state=$asked');
      expect(said, startsWith('HTTP/1.1 200'));
      expect(said, contains('Done &amp; over'));
      await pumpEventQueue();
      expect(state().user, 'Ann');
      await expectLater(visit('code=x'), throwsA(isA<SocketException>()));
    }, skip: !Platform.isLinux && !Platform.isMacOS);

    test('and needs no app of the person for a free account', () async {
      await account().beginSpotify(farewell: 'Done', back: 'Back');
      final home = Uri.parse(page.queryParameters['redirect_uri']!);
      expect(home.host, '127.0.0.1');
      expect(home.path, '/login');
      expect(page.queryParameters['client_id'], spotifyDesktopApp);
      final asked = page.queryParameters['state']!;
      final socket = await Socket.connect('127.0.0.1', home.port);
      socket.write(
        'GET /login?code=x&state=$asked HTTP/1.1\r\n'
        'Host: 127.0.0.1:${home.port}\r\nConnection: close\r\n\r\n',
      );
      final told = await utf8.decodeStream(socket);
      expect(told, contains('Done'));
      expect(told, contains('href="coda-music://spotify"'));
      await pumpEventQueue();
      expect(state().user, 'Ann One');
      expect(log.first.bodyFields['redirect_uri'], '$home');
      final kept = await const ServiceAccountStore().readAccount(service);
      expect(kept!.session['user'], 'ann1');
      expect(kept.session['device'], hasLength(40));
      expect(await account().spotifyApp(), isNull);
      await account().sync();
    });

    test('or by a code entered elsewhere', () async {
      said = [
        'authorization_pending',
        'slow_down',
        {
          'access_token': 'access',
          'refresh_token': 'refresh',
          'expires_in': 3600,
          'username': 'ann1',
        },
      ];
      final states = <ServiceLibraryState>[];
      container.listen(
        serviceLibraryProvider(service),
        (_, next) => states.add(next),
      );
      await account().connectSpotifyByCode();
      expect(said, isEmpty);
      expect(waits, 3);
      final shown = states.firstWhere((state) => state.code != null).code!;
      expect(shown.code, 'ABCDEF');
      expect(shown.address, 'spotify.com/pair');
      expect(state().user, 'Ann One');
      expect(state().waiting, isFalse);
      expect(state().byCode, isFalse);
      expect(state().code, isNull);
      await account().sync();
    });

    test('and a code that is refused or stopped signs nobody in', () async {
      said = ['access_denied'];
      await account().connectSpotifyByCode();
      expect(state().connected, isFalse);
      expect(state().waiting, isFalse);
      expect(state().problem, isNull);

      hold = Completer();
      final asking = account().connectSpotifyByCode();
      await pumpEventQueue();
      expect(state().code, isNotNull);
      await account().cancelSignIn();
      hold!.complete();
      hold = null;
      await asking;
      expect(state().connected, isFalse);
      expect(state().code, isNull);
      expect(state().problem, isNull);
    });

    test('and says when a code brings no name', () async {
      said = [
        {'access_token': 'access', 'refresh_token': 'r', 'expires_in': 3600},
      ];
      await account().connectSpotifyByCode();
      expect(state().connected, isFalse);
      expect(state().problem, ServiceProblem.nameless);
    });

    test('and a no is no failure', () async {
      await account().beginSpotify(
        clientId: 'c' * 32,
        farewell: 'Done',
        back: 'Back',
      );
      final asked = page.queryParameters['state']!;
      await account().finishSpotify(
        answer({'error': 'access_denied', 'state': asked}),
      );
      expect(state().waiting, isFalse);
      expect(state().connected, isFalse);
      expect(state().problem, isNull);
      expect(log, isEmpty);
    });
  });
}
