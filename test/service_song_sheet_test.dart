import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_song_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/service_copy_action.dart';
import 'package:mornye/widgets/service_song_sheet.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_music_service.dart';
import 'support/pocket_playlists.dart';

/// An account at a pretended service.
class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this._shop, this._changed);

  final FakeMusicService? _shop;
  final List<String> _changed;

  @override
  ServiceLibraryState build() => ServiceLibraryState(
    loaded: true,
    user: _shop == null ? null : 'Ann',
    library: _shop == null
        ? ServiceLibrary.empty
        : ServiceLibrary(
            playlists: [
              for (final row in _shop.library.playlists)
                row.copyWith(
                  keys: [
                    for (final song in _shop.lists[row.id]!.songs)
                      trackCollectionKey(song),
                  ],
                ),
            ],
          ),
  );

  @override
  Future<T> talk<T>(
    Future<T> Function(ServiceClient client) use, {
    ServiceHttp? web,
  }) => use(_shop!);

  @override
  Future<void> reread(String id) async => _changed.add('${service.name}:$id');
}

void main() {
  final one = worldSong('One');
  final two = worldSong('Two');
  late Map<LibraryService, FakeMusicService> shops;
  late List<String> changed;

  FakeMusicService shop(LibraryService service) =>
      shops[service] = FakeMusicService(service)
        ..sells([one, two])
        ..list('road', [one], name: 'Road')
        ..list('rain', [two], name: 'Rain')
        ..list('theirs', [one], name: 'Theirs', editable: false);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    shops = {};
    changed = [];
  });

  ProviderContainer open() => ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      for (final service in LibraryService.values)
        serviceLibraryProvider(
          service,
        ).overrideWith(() => _Account(service, shops[service], changed)),
      libraryCollectionsProvider.overrideWith(
        () => PocketPlaylists([
          for (final MapEntry(key: service, value: shop) in shops.entries)
            for (final MapEntry(key: id, value: list) in shop.lists.entries)
              pocketPlaylist(service.localPlaylistId(id), [
                ...list.songs,
                // The person put it there, and not at the service.
                if (id == 'rain') shop.own(one),
              ]),
        ]),
      ),
    ],
  );

  group('a song at a service', () {
    ({LibraryService service, Track track}) at(LibraryService service) =>
        (service: service, track: one);

    test('is in the playlists that had it when they were read', () async {
      shop(LibraryService.spotify);
      final container = open();
      addTearDown(container.dispose);
      final song = serviceSongProvider(at(LibraryService.spotify));
      container.listen(song, (_, _) {});
      final found = await container.read(song.future);
      expect(found!.places, [
        (id: 'road', name: 'Road', holds: true),
        (id: 'rain', name: 'Rain', holds: false),
      ]);
      // One without a code is known by what the service calls it.
      final bare = serviceSongProvider((
        service: LibraryService.spotify,
        track: worldSong('One', code: false),
      ));
      container.listen(bare, (_, _) {});
      expect(
        [
          for (final it in (await container.read(bare.future))!.places)
            it.holds,
        ],
        [true, false],
      );
    });

    test('changes at once, and back when the service fails', () async {
      final service = shop(LibraryService.youtubeMusic)..tellsPlaces = true;
      final container = open();
      addTearDown(container.dispose);
      final song = serviceSongProvider(at(LibraryService.youtubeMusic));
      container.listen(song, (_, _) {});
      await container.read(song.future);
      ServiceSong now() => container.read(song).requireValue!;
      final notifier = container.read(song.notifier);

      final liking = notifier.rate(SongRating.liked);
      expect(now().rating, SongRating.liked);
      expect(await liking, isNull);
      expect(await notifier.keepIn('rain', holds: true), isNull);
      expect(await notifier.keepIn('road', holds: false), isNull);
      expect(await notifier.keepInNew('New'), isNull);
      expect(service.log, [
        'rate One liked',
        'add One',
        'take One from road',
        'make New',
        'add One',
      ]);
      expect(
        [for (final it in now().places) (it.name, it.holds)],
        [('New', true), ('Road', false), ('Rain', true)],
      );
      expect(changed, [
        'youtubeMusic:liked',
        'youtubeMusic:rain',
        'youtubeMusic:road',
        'youtubeMusic:made-3',
      ]);

      changed.clear();
      service
        ..failing['rate'] = 1
        ..failing['take'] = 1
        ..problem = ServiceProblem.offline;
      final failing = notifier.rate(SongRating.disliked);
      expect(now().rating, SongRating.disliked);
      expect(await failing, ServiceProblem.offline);
      expect(now().rating, SongRating.liked);
      expect(
        await notifier.keepIn('rain', holds: false),
        ServiceProblem.offline,
      );
      expect(now().places.last.holds, isTrue);
      expect(changed, isEmpty);
    });

    test('is none where the service does not have it', () async {
      shop(LibraryService.spotify).songs.clear();
      final container = open();
      addTearDown(container.dispose);
      final song = serviceSongProvider(at(LibraryService.spotify));
      container.listen(song, (_, _) {});
      expect(await container.read(song.future), isNull);
    });
  });

  Future<void> settle(WidgetTester tester) async {
    // The sheet grows and shrinks with what it shows.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// A page with a button for each action [actions] gives.
  Future<void> show(
    WidgetTester tester,
    List<ContextMenuAction> Function(BuildContext context, WidgetRef ref)
    actions, {
    bool mornye = true,
  }) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = open();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.light(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Column(
                children: [
                  for (final action in actions(context, ref))
                    TextButton(
                      onPressed: action.onSelected,
                      child: Text(action.label),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool chosen(WidgetTester tester, String title) => tester
      .widget<SettingsItem>(find.widgetWithText(SettingsItem, title))
      .selected!;

  for (final mornye in [false, true]) {
    testWidgets('sorts a song at each service (Mornye: $mornye)', (
      tester,
    ) async {
      final youtube = shop(LibraryService.youtubeMusic)..tellsPlaces = true;
      final apple = shop(LibraryService.appleMusic);
      await show(
        tester,
        (context, ref) => [serviceSongMenuAction(context, ref, one)!],
        mornye: mornye,
      );
      await tester.tap(find.text('Save to Your Services'));
      await settle(tester);

      // Apple Music comes first, and takes nothing out.
      expect(chosen(tester, 'Road'), isTrue);
      expect(chosen(tester, 'Rain'), isFalse);
      expect(find.text('Theirs'), findsNothing);
      expect(find.textContaining('only lets Coda add songs'), findsOneWidget);
      await tester.tap(find.text('Road'));
      await tester.tap(find.text('Rain'));
      await settle(tester);
      expect(apple.log, ['add One']);
      expect(chosen(tester, 'Rain'), isTrue);

      await tester.tap(find.text('YouTube Music').first);
      await settle(tester);
      expect(find.textContaining('only lets Coda add songs'), findsNothing);
      await tester.tap(find.text('Dislike'));
      await tester.tap(find.text('Road'));
      await settle(tester);
      expect(youtube.log, ['rate One disliked', 'take One from road']);
      expect(chosen(tester, 'Dislike'), isTrue);
      expect(chosen(tester, 'Road'), isFalse);
      await tester.tap(find.text('Dislike'));
      await settle(tester);
      expect(youtube.log.last, 'rate One none');

      youtube
        ..failing['rate'] = 1
        ..problem = ServiceProblem.offline;
      await tester.tap(find.text('Like'));
      await settle(tester);
      expect(chosen(tester, 'Like'), isFalse);
      expect(find.textContaining('could not be reached'), findsOneWidget);
    });
  }

  testWidgets('asks again after a failure, and says what is missing', (
    tester,
  ) async {
    final spotify = shop(LibraryService.spotify)
      ..songs.clear()
      ..failing['find'] = 1;
    await show(
      tester,
      (context, ref) => [serviceSongMenuAction(context, ref, one)!],
    );
    await tester.tap(find.text('Save to Spotify'));
    await settle(tester);
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(find.text("Spotify doesn't have this song."), findsOneWidget);
    expect(spotify.log, isEmpty);
  });

  testWidgets('is in no menu while no service is linked', (tester) async {
    await show(tester, (context, ref) {
      expect(serviceSongMenuAction(context, ref, one), isNull);
      return const [];
    });
  });

  testWidgets('a playlist is renamed and deleted at its service', (
    tester,
  ) async {
    final spotify = shop(LibraryService.spotify);
    shop(LibraryService.appleMusic);
    await show(tester, (context, ref) {
      for (final none in [
        'pl_own',
        LibraryService.spotify.localPlaylistId('theirs'),
        LibraryService.appleMusic.localPlaylistId('road'),
      ]) {
        expect(servicePlaylistActions(context, ref, none), isEmpty);
      }
      return servicePlaylistActions(
        context,
        ref,
        LibraryService.spotify.localPlaylistId('road'),
      );
    });
    await tester.tap(find.text('Rename at Spotify'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText), 'Highway');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(spotify.log, ['rename road Highway']);
    expect(changed, ['spotify:road']);

    await tester.tap(find.text('Delete at Spotify'));
    await settle(tester);
    expect(find.textContaining('every device'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(spotify.log, hasLength(1));
    await tester.tap(find.text('Delete at Spotify'));
    await settle(tester);
    await tester.tap(find.text('Delete'));
    await settle(tester);
    expect(spotify.log.last, 'delete road');
  });
}
