import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/library_copy.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_copy_provider.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/settings/accounts_page.dart';
import 'package:mornye/screens/settings/library_copy_page.dart';
import 'package:mornye/services/service_library/library_copy_store.dart';
import 'package:mornye/services/service_library/service_account_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_music_service.dart';

const _toApple = (from: LibraryService.spotify, to: LibraryService.appleMusic);
const _toSpotify = (
  from: LibraryService.appleMusic,
  to: LibraryService.spotify,
);

/// An account at a pretended service.
class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this.shop, {this.user = 'Ann'});

  final FakeMusicService shop;
  final String? user;
  int _syncs = 0;
  ServiceProblem? _problem;

  @override
  ServiceLibraryState build() =>
      ServiceLibraryState(loaded: true, user: user, library: shop.library);

  @override
  Future<void> whenRead() async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<void> sync() async {
    _syncs++;
    state = state.copyWith(library: shop.library, problem: () => _problem);
  }

  @override
  Future<T> talk<T>(
    Future<T> Function(ServiceClient client) use, {
    ServiceHttp? web,
  }) => use(shop);

  @override
  Future<void> signOut({required bool removePlaylists}) async =>
      state = const ServiceLibraryState(loaded: true);
}

Widget _app(Widget page) => MaterialApp(
  theme: MornyeTheme.build(Brightness.dark),
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: page,
);

void main() {
  late Directory folder;
  late FakeMusicService spotify;
  late FakeMusicService apple;
  late _Account spotifyAccount;
  late _Account appleAccount;
  late DateTime now;
  var mobile = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('copy-');
    final songs = [worldSong('One'), worldSong('Two')];
    spotify = FakeMusicService(LibraryService.spotify)
      ..sells(songs)
      ..list('p', songs, name: 'Mix');
    apple = FakeMusicService(LibraryService.appleMusic)..sells(songs);
    now = DateTime(2101);
    mobile = false;
  });
  tearDown(() => folder.deleteSync(recursive: true));

  ProviderContainer open({
    String? appleUser = 'Bea',
    List<Override> more = const [],
  }) {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        serviceAccountStoreProvider.overrideWithValue(
          ServiceAccountStore(directory: () async => folder),
        ),
        serviceLibraryProvider(LibraryService.spotify).overrideWith(
          () => spotifyAccount = _Account(LibraryService.spotify, spotify),
        ),
        serviceLibraryProvider(LibraryService.appleMusic).overrideWith(
          () => appleAccount = _Account(
            LibraryService.appleMusic,
            apple,
            user: appleUser,
          ),
        ),
        playlistTwinsProvider.overrideWithValue(const []),
        libraryCopyClockProvider.overrideWithValue(() => now),
        libraryCopyOnMobileProvider.overrideWithValue(() async => mobile),
        ...more,
      ],
    );
    container.listen(libraryCopyProvider, (_, _) {});
    return container;
  }

  Future<LibraryCopyNotifier> notifier(ProviderContainer container) async {
    final copier = container.read(libraryCopyProvider.notifier);
    while (!container.read(libraryCopyProvider).loaded) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    return copier;
  }

  group('a copy', () {
    test('goes on by itself every day once that is chosen', () async {
      final container = open();
      addTearDown(container.dispose);
      final copier = await notifier(container);
      LibraryCopyState state() => container.read(libraryCopyProvider);
      await copier.check();
      expect(apple.lists, isEmpty);

      await copier.choose(_toApple, const LibraryCopyChoice(daily: true));
      await copier.check();
      expect(apple.namesIn('made-0'), ['One', 'Two']);
      expect(state().result(_toApple).copied, 2);
      expect(state().result(_toApple).finishedAt, now);
      expect(appleAccount._syncs, greaterThan(0));

      spotify
        ..sells([worldSong('Three')])
        ..list('p', [worldSong('Three')], name: 'Mix');
      apple.sells([worldSong('Three')]);
      now = now.add(const Duration(hours: 23));
      await copier.check();
      expect(apple.namesIn('made-0'), ['One', 'Two']);
      now = now.add(const Duration(hours: 1));
      mobile = true;
      await copier.setWifiOnly(true);
      await copier.check();
      expect(apple.namesIn('made-0'), ['One', 'Two']);
      mobile = false;
      await copier.check();
      expect(apple.namesIn('made-0'), ['One', 'Two', 'Three']);
    });

    test(
      'that a service broke off goes on later, even after a start',
      () async {
        apple
          ..failing['add'] = 1
          ..problem = ServiceProblem.busy;
        final first = open();
        final copier = await notifier(first);
        await copier.copy(_toApple);
        final failed = first.read(libraryCopyProvider);
        expect(failed.failed, _toApple);
        expect(failed.failure?.service, LibraryService.appleMusic);
        expect(failed.result(_toApple).open, isTrue);
        await copier.check();
        expect(apple.namesIn('made-0'), isEmpty);
        first.dispose();

        now = now.add(const Duration(hours: 3));
        final second = open();
        addTearDown(second.dispose);
        await (await notifier(second)).check();
        expect(apple.lists, hasLength(1));
        expect(apple.namesIn('made-0'), ['One', 'Two']);
        expect(second.read(libraryCopyProvider).failure, isNull);
      },
    );

    test('a library that could not be read copies nothing', () async {
      final container = open();
      addTearDown(container.dispose);
      final copier = await notifier(container);
      container.read(serviceLibraryProvider(LibraryService.appleMusic));
      appleAccount._problem = ServiceProblem.signedOut;
      await copier.copy(_toApple);
      expect(apple.log, isEmpty);
      final state = container.read(libraryCopyProvider);
      expect(state.failure?.service, LibraryService.appleMusic);
      // Only the person can help here.
      expect(state.result(_toApple).open, isFalse);
    });

    test('is forgotten with the account', () async {
      final container = open();
      addTearDown(container.dispose);
      final copier = await notifier(container);
      await copier.choose(_toApple, const LibraryCopyChoice(daily: true));
      await copier.copy(_toApple);
      await spotifyAccount.signOut(removePlaylists: false);
      await pumpEventQueue();
      while (container.read(libraryCopyProvider).choice(_toApple).daily) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final state = container.read(libraryCopyProvider);
      expect(state.result(_toApple).finishedAt, isNull);
      await copier.check();
      expect(apple.lists, hasLength(1));
    });

    test('a playlist chosen again is made again', () async {
      final container = open();
      addTearDown(container.dispose);
      final copier = await notifier(container);
      await copier.copy(_toApple);
      apple.lists.clear();
      now = now.add(const Duration(days: 2));
      await copier.copy(_toApple);
      expect(apple.lists, isEmpty);
      await copier.choose(_toApple, const LibraryCopyChoice(playlists: {}));
      await copier.choose(_toApple, const LibraryCopyChoice());
      await copier.copy(_toApple);
      expect(apple.namesIn('made-0'), ['One', 'Two']);
    });
  });

  test('what was chosen comes back from the file', () async {
    final store = LibraryCopyStore(() async => folder);
    expect((await store.readChoices()).wifiOnly, isFalse);
    await store.writeChoices((
      routes: {
        _toSpotify: const LibraryCopyChoice(
          kinds: {LibraryCopyKind.artists, LibraryCopyKind.playlists},
          playlists: {'a'},
          daily: true,
        ),
      },
      wifiOnly: true,
    ));
    final read = await store.readChoices();
    expect(read.wifiOnly, isTrue);
    expect(read.routes[_toSpotify]!.kinds, hasLength(2));
    expect(read.routes[_toSpotify]!.playlists, {'a'});
    expect(read.routes[_toSpotify]!.daily, isTrue);
    expect(read.routes[_toApple]!.playlists, isNull);
    expect(const LibraryCopyChoice(kinds: {}).isEmpty, isTrue);
    expect(read.routes[_toSpotify]!.isEmpty, isFalse);
  });

  group('the page', () {
    late ProviderContainer container;

    Future<void> show(
      WidgetTester tester,
      Widget page, {
      String? appleUser = 'Bea',
      List<Override> more = const [],
    }) async {
      tester.view
        ..physicalSize = const Size(400, 1400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // The files are read in real time, not in that of the test.
      await tester.runAsync(() async {
        container = open(appleUser: appleUser, more: more);
        await notifier(container);
      });
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: _app(page)),
      );
      await tester.pumpAndSettle();
    }

    LibraryCopyState state() => container.read(libraryCopyProvider);

    /// Lets the files be written, and a copy come to its end.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4000 && (i < 10 || state().running != null); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(state().running, isNull);
      await tester.pumpAndSettle();
    }

    testWidgets('copies what is chosen, and says what is missing', (
      tester,
    ) async {
      apple.songs.remove('Two');
      await show(tester, const LibraryCopyPage());
      // Apple Music comes first, so the copy goes to Spotify.
      expect(find.text('Copy to Spotify'), findsOneWidget);
      await tester.tap(find.text('Spotify'));
      await tester.pumpAndSettle();
      expect(find.text('Copy to Apple Music'), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      await tester.tap(find.widgetWithText(SettingsSwitchItem, 'Albums'));
      await settle(tester);
      expect(state().choice(_toApple).kinds, {
        LibraryCopyKind.favorites,
        LibraryCopyKind.playlists,
      });
      await tester.tap(find.text('Copy to Apple Music'));
      await settle(tester);
      expect(apple.namesIn('made-0'), ['One']);
      expect(find.textContaining('1 item added in all'), findsOneWidget);
      await tester.tap(find.text('Not at Apple Music'));
      await tester.pumpAndSettle();
      expect(find.text('Two'), findsOneWidget);
      expect(find.text('Ann · Mix'), findsOneWidget);
      apple.sells([worldSong('Two')]);
      await tester.tap(find.text('Look Again Now'));
      await settle(tester);
      expect(apple.namesIn('made-0'), ['One', 'Two']);
      expect(find.text('Two'), findsNothing);
    });

    testWidgets('chooses playlists one by one', (tester) async {
      spotify.list('q', [worldSong('One')], name: 'Road');
      await show(tester, const LibraryCopyPlaylistsPage(route: _toApple));
      final all = find.widgetWithText(SettingsSwitchItem, 'All Playlists');
      expect(tester.widget<SettingsSwitchItem>(all).value, isTrue);
      await tester.tap(find.text('Road'));
      await settle(tester);
      expect(state().choice(_toApple).playlists, {'p'});
      expect(tester.widget<SettingsSwitchItem>(all).value, isFalse);
      await tester.tap(find.text('Mix'));
      await settle(tester);
      expect(
        state().choice(_toApple).kinds,
        isNot(contains(LibraryCopyKind.playlists)),
      );
      await tester.tap(find.text('Road'));
      await settle(tester);
      expect(state().choice(_toApple).playlists, {'q'});
      expect(
        state().choice(_toApple).kinds,
        contains(LibraryCopyKind.playlists),
      );
    });

    testWidgets('says why a copy failed, and stops one', (tester) async {
      spotify
        ..failing['read p'] = 1
        ..problem = ServiceProblem.offline;
      await show(tester, const LibraryCopyPage());
      await tester.tap(find.text('Spotify'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy to Apple Music'));
      await settle(tester);
      expect(
        find.textContaining('Spotify could not be reached'),
        findsOneWidget,
      );
    });

    testWidgets('is reached from the accounts', (tester) async {
      await show(tester, const AccountsPage());
      await tester.scrollUntilVisible(find.text('Copy Library'), 200);
      await tester.tap(find.text('Copy Library'));
      await tester.pumpAndSettle();
      expect(find.text('Copy to Spotify'), findsOneWidget);
    });

    testWidgets('goes from any service to any other', (tester) async {
      final tube = FakeMusicService(LibraryService.youtubeMusic)
        ..sells([worldSong('One'), worldSong('Two')]);
      await show(
        tester,
        const LibraryCopyPage(),
        more: [
          serviceLibraryProvider(
            LibraryService.youtubeMusic,
          ).overrideWith(() => _Account(LibraryService.youtubeMusic, tube)),
        ],
      );
      expect(find.text('Copy to'), findsOneWidget);
      expect(find.text('Copy to Spotify'), findsOneWidget);
      await tester.tap(find.text('YouTube Music').last);
      await tester.pumpAndSettle();
      expect(find.text('Copy to YouTube Music'), findsOneWidget);
      // The other end stays where it was.
      await tester.tap(find.text('Spotify').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy to YouTube Music'));
      await settle(tester);
      expect(tube.namesIn('made-0'), ['One', 'Two']);
      expect(apple.lists, isEmpty);
      // One that is both gives up its other end.
      await tester.tap(find.text('YouTube Music').first);
      await tester.pumpAndSettle();
      expect(find.text('Copy to Spotify'), findsOneWidget);
    });

    testWidgets('needs two services', (tester) async {
      await show(tester, const LibraryCopyPage(), appleUser: null);
      expect(find.textContaining('Connect two music services'), findsOneWidget);
      expect(find.text('Copy to Spotify'), findsNothing);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _app(const AccountsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Copy Library'), findsNothing);
    });
  });
}
