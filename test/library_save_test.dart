import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/library_save.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/playback_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/collection_header_actions.dart';

import 'support/fixed_settings.dart';
import 'support/tooltip_finder.dart';

final _tracks = [
  for (var i = 1; i <= 3; i++)
    Track(
      id: 'example-$i',
      name: 'Song $i',
      artistName: 'Example Artist',
      albumName: 'Example Album',
      duration: 180,
    ),
];

class _Collections extends LibraryCollectionsNotifier {
  final _calls = <String>[];

  @override
  LibraryCollectionsState build() => LibraryCollectionsState(isLoaded: true);

  @override
  Future<String> createPlaylistAs(String id, String name) async {
    _calls.add('create $name');
    final now = DateTime(2026);
    state = state.copyWith(
      playlists: [
        UserPlaylistCollection(
          id: id,
          name: name,
          createdAt: now,
          updatedAt: now,
          tracks: const [],
        ),
      ],
    );
    return id;
  }

  @override
  Future<PlaylistAddBatchResult> addMirroredTracks(
    String playlistId,
    Iterable<Track> tracks,
  ) async {
    _calls.add('add ${tracks.length}');
    return PlaylistAddBatchResult(
      addedCount: tracks.length,
      alreadyInPlaylistCount: 0,
    );
  }

  @override
  Future<int> deletePlaylists(Iterable<String> playlistIds) async {
    _calls.add('delete');
    state = state.copyWith(playlists: const []);
    return playlistIds.length;
  }
}

class _Saved extends SavedAlbumsNotifier {
  bool _fails = false;

  @override
  List<SavedAlbum> build() => const [];

  @override
  Future<void> save(SavedAlbum album, List<Track> tracks) async {
    if (_fails) throw StateError('no room');
    state = [album];
  }

  @override
  Future<void> remove(String key) async => state = const [];
}

class _Playback extends PlaybackController {
  final played = <String>[];

  @override
  Future<void> playTrackList(
    List<Track> tracks, {
    int startIndex = 0,
    String? startPath,
    bool stream = false,
  }) async => played.add('${tracks.length} from $startIndex, stream $stream');
}

class _Home {
  final collections = _Collections();
  final saved = _Saved();
  final playback = _Playback();
  int downloads = 0;
}

Future<_Home> _pump(
  WidgetTester tester, {
  bool downloads = false,
  bool mornye = false,
  bool album = true,
}) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final home = _Home();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsProvider.overrideWith(
          () => FixedSettingsNotifier(
            AppSettings(
              songTapMode: downloads
                  ? AppSettings.songTapDownload
                  : AppSettings.songTapStream,
            ),
          ),
        ),
        libraryCollectionsProvider.overrideWith(() => home.collections),
        savedAlbumsProvider.overrideWith(() => home.saved),
        playbackProvider.overrideWith(() => home.playback),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(null),
        ),
      ],
      child: MaterialApp(
        theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: CollectionHeaderActions(
              tracks: _tracks,
              collection: album
                  ? OnlineCollection.album(
                      id: 'example-a:7',
                      source: 'example-a',
                      name: 'Example Album',
                      artist: 'Example Artist',
                      cover: null,
                      tracks: _tracks,
                    )
                  : OnlineCollection.playlist(
                      id: 'example-a:7',
                      source: 'example-a',
                      name: 'Example Mix',
                      cover: null,
                      tracks: _tracks,
                    ),
              onLoveAll: () {},
              downloadIcon: Icons.download_rounded,
              onDownloadAll: () async => home.downloads++,
              addToPlaylistIcon: Icons.add_rounded,
              onAddToPlaylist: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return home;
}

void main() {
  setUp(() => debugDesktopPlatformOverride = false);
  tearDown(() => debugDesktopPlatformOverride = null);

  for (final mornye in [false, true]) {
    final design = mornye ? 'Mornye' : 'Material';

    testWidgets('an online album downloads only once it is in the Library '
        '($design)', (tester) async {
      final home = await _pump(tester, mornye: mornye);
      expect(findByTooltip('Download'), findsNothing);
      expect(find.textContaining('Download'), findsNothing);

      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(home.playback.played, isNotEmpty);
      expect(home.playback.played.single, endsWith('stream true'));

      await tester.tap(findByTooltip('Add to Library'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(home.saved.state.single.name, 'Example Album');
      expect(home.saved.state.single.count, 3);
      expect(find.text('Example Album is in your Library'), findsOneWidget);
      expect(findByTooltip('Add to Library'), findsNothing);
      expect(home.downloads, 0);

      await tester.tap(findByTooltip('Download'));
      expect(home.downloads, 1);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('with downloads chosen the header downloads ($design)', (
      tester,
    ) async {
      final home = await _pump(tester, downloads: true, mornye: mornye);
      expect(findByTooltip('Add to Library'), findsNothing);
      await tester.tap(find.textContaining('Download'));
      expect(home.downloads, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a playlist becomes one of the person\'s own', (tester) async {
    final home = await _pump(tester, album: false);
    await tester.tap(findByTooltip('Add to Library'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(home.collections._calls, ['create Example Mix', 'add 3']);
    expect(
      home.collections.state.playlists.single.id,
      savedPlaylistId('7', 'example-a'),
    );
    expect(findByTooltip('Download'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('an album that could not be added says so', (tester) async {
    final home = await _pump(tester);
    home.saved._fails = true;
    await tester.tap(findByTooltip('Add to Library'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.libraryAddFailed), findsOneWidget);
    expect(findByTooltip('Add to Library'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  test('a saved playlist keeps one id, fit for a file name', () {
    final id = savedPlaylistId('example-a:7', 'example-a');
    expect(id, savedPlaylistId('7', 'example-a'));
    expect(id, isNot(savedPlaylistId('7', 'example-b')));
    expect(id, matches(RegExp(r'^pl_online_[0-9a-f]{20}$')));
  });
}
