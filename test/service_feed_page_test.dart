import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_feed.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/home_context_provider.dart';
import 'package:mornye/providers/playback_provider.dart';
import 'package:mornye/providers/service_feed_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/home_tab.dart';
import 'package:mornye/screens/playlist_screen.dart';
import 'package:mornye/services/service_library/service_account_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_feeds.dart';

import 'support/coda_app.dart';
import 'support/fake_music_service.dart';

const _spotify = LibraryService.spotify;
const _apple = LibraryService.appleMusic;
const _youtube = LibraryService.youtubeMusic;

/// Keeps the pages in memory.
class _Store extends ServiceAccountStore {
  _Store();

  final homes = <LibraryService, KeptFeed>{};

  @override
  Future<KeptFeed?> readHome(LibraryService service) async => homes[service];

  @override
  Future<void> writeHome(LibraryService service, KeptFeed home) async =>
      homes[service] = home;
}

/// Answers with the pages a test gives it.
class _Pages implements ServiceFeeds {
  final asked = <String>[];
  Object? Function(String request) answer = (_) => ServiceFeed.empty;

  /// Holds answers back until it completes.
  Completer<void>? gate;

  @override
  Future<ServiceFeed> read(
    ServicePage page, {
    String? topic,
    String? rest,
  }) async {
    final request = [page.name, ?topic, ?rest].join(' ');
    asked.add(request);
    final given = answer(request);
    await gate?.future;
    return switch (given) {
      final ServiceProblem problem => throw ServiceException(problem),
      final ServiceFeed feed => feed,
      _ => ServiceFeed.empty,
    };
  }
}

class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this._shop, this._user, {this.owns = true});

  final FakeMusicService _shop;
  final String? _user;
  final bool owns;

  @override
  ServiceLibraryState build() =>
      ServiceLibraryState(loaded: true, user: _user, playsSongs: owns);

  void enter(String? user) =>
      state = ServiceLibraryState(loaded: true, user: user, playsSongs: owns);

  @override
  Future<T> talk<T>(
    Future<T> Function(ServiceClient client) use, {
    ServiceHttp? web,
  }) async => state.connected
      ? use(_shop)
      : throw const ServiceException(ServiceProblem.signedOut);

  @override
  Future<ServiceAlbum?> album(String id, {ServiceAlbum? seen}) async => seen;
}

class _Playback extends PlaybackController {
  final played = <String>[];

  @override
  Future<void> playTrackList(
    List<Track> tracks, {
    int startIndex = 0,
    String? startPath,
    bool stream = false,
  }) async => played.add(
    '${[for (final track in tracks) track.name].join(',')} at $startIndex',
  );
}

ServiceTile _tile(ServiceTileKind kind, String name) => ServiceTile(
  kind: kind,
  id: 'spotify:${kind.name}:$name',
  name: name,
  about: 'About $name',
);

ServiceTile _song(String name) => ServiceTile.song(worldSong(name));

ServiceFeed _feed(
  List<(String, List<ServiceTile>)> shelves, {
  List<ServiceTopic> topics = const [],
  String? rest,
}) => ServiceFeed(
  shelves: [
    for (final (title, tiles) in shelves)
      ServiceShelf(title: title, tiles: tiles),
  ],
  topics: topics,
  rest: rest,
);

void main() {
  late _Store store;
  late Map<LibraryService, _Pages> pages;
  late Map<LibraryService, _Account> accounts;

  setUp(() {
    store = _Store();
    pages = {for (final service in LibraryService.values) service: _Pages()};
    accounts = {};
  });

  List<Override> overrides(
    Set<LibraryService> linked, {
    bool owns = true,
    Stream<bool>? offline,
  }) => [
    for (final service in LibraryService.values)
      serviceLibraryProvider(service).overrideWith(
        () => accounts[service] = _Account(
          service,
          FakeMusicService(service)..feeds = pages[service],
          linked.contains(service) ? 'Ann' : null,
          owns: owns,
        ),
      ),
    serviceAccountStoreProvider.overrideWithValue(store),
    homeOfflineProvider.overrideWith((_) => offline ?? Stream.value(false)),
  ];

  group('a page', () {
    late ProviderContainer container;

    void open(Set<LibraryService> linked, {Stream<bool>? offline}) {
      container = ProviderContainer(
        overrides: overrides(linked, offline: offline),
      );
      addTearDown(container.dispose);
    }

    ServiceFeedKey key(
      LibraryService service, [
      ServicePage page = ServicePage.home,
      String topic = '',
    ]) => (service: service, page: page, topic: topic);

    Future<ServiceFeedState> read(ServiceFeedKey key) {
      container.listen(serviceFeedProvider(key), (_, _) {});
      return container.read(serviceFeedProvider(key).future);
    }

    ServiceFeedState now(ServiceFeedKey key) =>
        container.read(serviceFeedProvider(key)).requireValue;
    List<String> titles(ServiceFeedState state) => [
      for (final shelf in state.feed.shelves) shelf.title,
    ];

    test(
      'Home is there at once the next time, and read again if old',
      () async {
        open({_spotify});
        final home = key(_spotify);
        store.homes[_spotify] = (
          at: DateTime.now().subtract(const Duration(hours: 2)),
          feed: _feed([
            ('Before', [_song('One')]),
          ]),
        );
        pages[_spotify]!.answer = (_) => _feed([
          ('After', [_song('Two')]),
        ]);
        expect(titles(await read(home)), ['Before']);
        await pumpEventQueue();
        expect(titles(now(home)), ['After']);
        expect(store.homes[_spotify]!.feed.shelves.single.title, 'After');
        expect(pages[_spotify]!.asked, ['home']);

        // What was read a moment ago does.
        container.invalidate(serviceFeedProvider(home));
        expect(titles(await read(home)), ['After']);
        await pumpEventQueue();
        expect(pages[_spotify]!.asked, ['home']);

        // Unless the person asks.
        await container.read(serviceFeedProvider(home).notifier).refresh();
        expect(pages[_spotify]!.asked, ['home', 'home']);
      },
    );

    test('goes on where it ended, and keeps what it has', () async {
      open({_apple});
      final recent = key(_apple, ServicePage.recent);
      final shop = pages[_apple]!;
      shop.answer = (request) => switch (request) {
        'recent' => _feed([
          ('', [_song('One')]),
        ], rest: 'two'),
        'recent two' => ServiceProblem.busy,
        _ => null,
      };
      expect((await read(recent)).feed.rest, 'two');
      final notifier = container.read(serviceFeedProvider(recent).notifier);
      await notifier.more();
      expect(now(recent).problem, ServiceProblem.busy);
      expect(now(recent).feed.shelves, hasLength(1));

      shop.answer = (_) => _feed([
        ('', [_song('Two')]),
      ]);
      await notifier.more();
      expect(now(recent).problem, isNull);
      expect(
        [
          for (final shelf in now(recent).feed.shelves)
            for (final tile in shelf.tiles) tile.name,
        ],
        ['One', 'Two'],
      );
      // Nothing follows.
      await notifier.more();
      expect(shop.asked, ['recent', 'recent two', 'recent two']);
      expect(store.homes, isEmpty);
    });

    test('an answer to the page before is dropped', () async {
      open({_apple});
      final home = key(_apple);
      final shop = pages[_apple]!
        ..answer = (_) => _feed([
          ('First', [_song('One')]),
        ], rest: 'more');
      await read(home);
      final gate = shop.gate = Completer();
      shop.answer = (_) => _feed([
        ('More', [_song('Late')]),
      ]);
      final more = container.read(serviceFeedProvider(home).notifier).more();
      expect(now(home).more, isTrue);
      shop
        ..gate = null
        ..answer = (_) => _feed([
          ('New', [_song('Two')]),
        ]);
      await container.read(serviceFeedProvider(home).notifier).refresh();
      gate.complete();
      await more;
      expect(titles(now(home)), ['New']);
      expect(now(home).more, isFalse);
    });

    test('the page of someone who left is not kept', () async {
      open({_apple});
      final gate = pages[_apple]!.gate = Completer();
      pages[_apple]!.answer = (_) => _feed([
        ('Hers', [_song('One')]),
      ]);
      final reading = read(key(_apple)).then((_) {}, onError: (_) {});
      await pumpEventQueue();
      accounts[_apple]!.enter(null);
      gate.complete();
      await pumpEventQueue();
      expect(store.homes, isEmpty);
      container.dispose();
      await reading.timeout(const Duration(seconds: 1), onTimeout: () {});
    });

    test('without a connection it comes once there is one', () async {
      final offline = StreamController<bool>();
      addTearDown(offline.close);
      open({_apple}, offline: offline.stream);
      final shop = pages[_apple]!..answer = (_) => ServiceProblem.offline;
      await expectLater(read(key(_apple)), throwsA(isA<ServiceException>()));
      offline.add(true);
      await pumpEventQueue();
      shop.answer = (_) => _feed([
        ('Here', [_song('One')]),
      ]);
      offline.add(false);
      await pumpEventQueue();
      expect(titles(now(key(_apple))), ['Here']);
    });

    test("Coda's Home has the first shelves of each service", () async {
      open({_spotify, _apple});
      ServiceFeed many(String name) => _feed([
        for (var i = 1; i < 6; i++) ('$name $i', [_song('$name $i')]),
      ]);
      pages[_spotify]!.answer = (_) => many('S');
      final gate = pages[_apple]!.gate = Completer();
      pages[_apple]!.answer = (_) => many('A');
      container.listen(homeServiceShelvesProvider, (_, _) {});
      expect(container.read(homeServiceShelvesProvider).isLoading, isTrue);
      await pumpEventQueue();
      List<String> shown() => [
        for (final row in container.read(homeServiceShelvesProvider).value!)
          row.shelf.title,
      ];
      expect(shown(), ['S 1', 'S 2']);
      gate.complete();
      await pumpEventQueue();
      expect(shown(), unorderedEquals(['A 1', 'A 2', 'S 1', 'S 2']));

      accounts[_apple]!.enter(null);
      await pumpEventQueue();
      expect(shown(), ['S 1', 'S 2', 'S 3']);
    });

    test("an app of one's own at Spotify has no pages", () {
      container = ProviderContainer(
        overrides: overrides({_spotify, _youtube}, owns: false),
      );
      addTearDown(container.dispose);
      expect(container.read(feedServicesProvider), [_youtube]);
    });
  });

  group('on a phone', () {
    setUpCoda();
    late _Playback playback;

    Future<void> pump(
      WidgetTester tester,
      Widget home,
      Set<LibraryService> linked, {
      Size size = codaPhone,
    }) async {
      await pumpCoda(
        tester,
        home: home,
        size: size,
        settings: codaTestSettings.copyWith(localLibraryEnabled: false),
        overrides: [
          ...overrides(linked),
          playbackProvider.overrideWith(() => playback = _Playback()),
        ],
      );
      await settleCoda(tester);
    }

    testWidgets('a service shows its pages, topics and lists', (tester) async {
      final shop = pages[_spotify]!;
      shop.answer = (request) => switch (request) {
        'home' => _feed(
          [
            (
              'Made for Ann',
              [
                _tile(ServiceTileKind.playlist, 'Daily Mix'),
                _tile(ServiceTileKind.album, 'Blue'),
              ],
            ),
          ],
          topics: [(id: 'music', name: 'Music')],
        ),
        'home music' => _feed([
          ('Only music', [_song('One')]),
        ]),
        'most' => _feed(
          [
            ('', [_song('One'), _song('Two')]),
          ],
          topics: [(id: 'a', name: ''), (id: 'b', name: '')],
        ),
        'most b' => _feed([
          ('', [_song('Three')]),
        ]),
        'releases' => ServiceProblem.busy,
        _ => null,
      };
      await pump(tester, const ServiceFeedPage(service: _spotify), {_spotify});
      expect(find.text('MADE FOR ANN'), findsOneWidget);
      expect(find.text('Daily Mix'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('service-topic-music')));
      await settleCoda(tester);
      expect(find.text('ONLY MUSIC'), findsOneWidget);
      // The way back stays.
      await tester.tap(find.byKey(const ValueKey('service-topic-')));
      await settleCoda(tester);
      expect(find.text('MADE FOR ANN'), findsOneWidget);

      await tester.tap(find.text('Top'));
      await settleCoda(tester);
      expect(find.text('SONGS'), findsOneWidget);
      expect(find.text('1:40'), findsNWidgets(2));
      await tester.tap(find.text('Two'));
      await settleCoda(tester);
      expect(playback.played, ['One,Two at 1']);
      await tester.tap(find.byKey(const ValueKey('service-topic-b')));
      await settleCoda(tester);
      expect(find.text('Three'), findsOneWidget);

      await tester.tap(find.text('Recent'));
      await settleCoda(tester);
      expect(find.text('Nothing here yet'), findsOneWidget);

      await tester.tap(find.text('New'));
      await settleCoda(tester);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('it reads on when its end comes near', (tester) async {
      pages[_apple]!.answer = (request) => switch (request) {
        'home' => _feed([
          for (var i = 0; i < 6; i++)
            ('Shelf $i', [_tile(ServiceTileKind.album, 'Album $i')]),
        ], rest: 'next'),
        'home next' => _feed([
          ('The last', [_tile(ServiceTileKind.album, 'Final')]),
        ]),
        _ => null,
      };
      await pump(tester, const ServiceFeedPage(service: _apple), {_apple});
      expect(pages[_apple]!.asked, ['home']);
      expect(find.text('New'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('THE LAST'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(pages[_apple]!.asked, ['home', 'home next']);
      expect(tester.takeException(), isNull);
    });

    testWidgets("Coda's Home shows them, and opens what is in them", (
      tester,
    ) async {
      pages[_spotify]!.answer = (_) => _feed([
        (
          'Made for Ann',
          [
            _tile(ServiceTileKind.album, 'Blue'),
            _tile(ServiceTileKind.playlist, 'Daily Mix'),
            _song('One'),
          ],
        ),
      ]);
      await pump(tester, const HomeTab(mode: HomeTabMode.browse), {
        _spotify,
      }, size: const Size(700, 4000));
      expect(find.text('MADE FOR ANN'), findsOneWidget);
      await tester.tap(find.text('One'));
      await settleCoda(tester);
      expect(playback.played, ['One at 0']);

      await tester.tap(find.text('Blue'));
      await settleCoda(tester);
      expect(find.byType(AlbumScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settleCoda(tester);

      await tester.tap(find.text('Daily Mix'));
      await settleCoda(tester);
      expect(find.byType(PlaylistScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settleCoda(tester);

      await tester.tap(find.text('MADE FOR ANN'));
      await settleCoda(tester);
      expect(find.byType(ServiceFeedPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
