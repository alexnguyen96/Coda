import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_view_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/library_tracks_folder_screen.dart';
import 'package:mornye/screens/mornye_library_screen.dart';
import 'package:mornye/screens/service_library_screen.dart';
import 'package:mornye/screens/service_section_screen.dart';
import 'package:mornye/screens/settings/accounts_page.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/cached_cover_image.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/mornye_library_sections.dart';
import 'package:mornye/widgets/service_glyph.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/coda_app.dart';

const _spotify = LibraryService.spotify;
const _apple = LibraryService.appleMusic;

const _song = Track(
  id: 'spotify:track:1',
  name: 'First Song',
  artistName: 'Ann',
  albumName: 'Blue',
  duration: 100,
);

final _library = ServiceLibrary(
  syncedAt: DateTime(2026, 12, 28, 14, 5),
  playlists: const [
    ServicePlaylist(id: 'here', name: 'Here', count: 4),
    ServicePlaylist(
      id: 'gone',
      name: 'Gone',
      count: 5,
      link: PlaylistLink.removed,
    ),
    ServicePlaylist(id: 'theirs', name: 'Theirs', link: PlaylistLink.withheld),
  ],
  albums: const [
    ServiceAlbum(
      id: 'spotify:album:1',
      name: 'Blue',
      artist: 'Ann',
      tracks: [_song],
    ),
  ],
  artists: const [ServiceArtist(id: 'spotify:artist:1', name: 'Ann')],
);

/// What the other service has: one album and artist more, and a playlist of
/// the same name.
final _appleLibrary = ServiceLibrary(
  syncedAt: DateTime(2026, 12, 28, 14, 5),
  playlists: _library.playlists,
  albums: const [
    ServiceAlbum(id: 'apple-music:album:1', name: 'Red', artist: 'Bob'),
    ServiceAlbum(
      id: 'apple-music:album:2',
      name: 'Blue - Single',
      artist: 'Ann & Bob',
    ),
  ],
  artists: const [
    ServiceArtist(id: 'apple-music:artist:1', name: 'Bob'),
    ServiceArtist(id: 'apple-music:artist:2', name: 'ANN'),
  ],
);

class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this._initial);

  final ServiceLibraryState _initial;
  final calls = <String>[];

  @override
  ServiceLibraryState build() => _initial;

  @override
  Future<void> refresh() async => calls.add('refresh');

  @override
  Future<void> sync() async => calls.add('sync');

  @override
  Future<String?> spotifyApp() async => null;

  @override
  Future<void> beginSpotify({
    String? clientId,
    required String farewell,
    required String back,
  }) async {
    calls.add('spotify $clientId');
    state = state.copyWith(waiting: true);
  }

  @override
  Future<void> connectSpotifyByCode() async {
    calls.add('code');
    state = state.copyWith(waiting: true, byCode: true);
  }

  void bringCode() => state = state.copyWith(
    code: SpotifyCode(
      code: 'ABCDEF',
      address: 'spotify.com/pair',
      page: Uri.https('spotify.com', '/pair', {'code': 'ABCDEF'}),
      interval: const Duration(seconds: 5),
      end: DateTime(2100),
      secret: 'secret',
    ),
  );

  @override
  Future<void> cancelSignIn() async => state = state.copyWith(waiting: false);

  @override
  Future<bool> useMediaUserToken(String pasted) async {
    calls.add('token $pasted');
    return true;
  }

  @override
  Future<void> signOut({required bool removePlaylists}) async =>
      calls.add('out $removePlaylists');

  @override
  Future<void> bringBack(String playlistId) async =>
      calls.add('back $playlistId');

  @override
  Future<ServiceAlbum?> album(String id, {ServiceAlbum? seen}) async =>
      _library.albums.where((album) => album.id == id).firstOrNull;
}

void main() {
  setUpCoda();
  late _Account spotify;
  late _Account apple;
  late SpotifySongs songs;
  final opened = <Uri>[];

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    bool connected = true,
    ServiceProblem? problem,
    (ServiceStep, int, int)? syncing,
    String? cover,
    Size size = codaPhone,
    bool paper = false,
    bool twins = false,
    bool playsSongs = false,
  }) async {
    _Account account(LibraryService service) => _Account(
      service,
      connected
          ? ServiceLibraryState(
              loaded: true,
              user: 'ann@home',
              playsSongs: playsSongs && service == _spotify,
              library: twins && service == _apple ? _appleLibrary : _library,
              problem: problem,
              syncing: syncing != null,
              step: syncing?.$1 ?? ServiceStep.playlists,
              done: syncing?.$2 ?? 0,
              total: syncing?.$3 ?? 0,
            )
          : ServiceLibraryState(loaded: true, problem: problem),
    );
    spotify = account(_spotify);
    apple = account(_apple);
    await pumpCoda(
      tester,
      home: home,
      size: size,
      paper: paper,
      collections: LibraryCollectionsState(
        isLoaded: true,
        playlists: [
          UserPlaylistCollection(
            id: _spotify.localPlaylistId('here'),
            name: 'Here',
            coverImagePath: cover,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            tracks: [
              if (twins)
                CollectionTrackEntry(
                  key: 'spotify:1',
                  track: _song,
                  addedAt: DateTime(2026),
                ),
            ],
          ),
          if (twins)
            UserPlaylistCollection(
              id: _apple.localPlaylistId('here'),
              name: 'Here',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              tracks: [
                CollectionTrackEntry(
                  key: 'apple:1',
                  track: _song.copyWith(id: 'apple:1', name: 'Apple Song'),
                  addedAt: DateTime(2026),
                ),
              ],
            ),
        ],
      ),
      overrides: [
        serviceLibraryProvider(_spotify).overrideWith(() => spotify),
        serviceLibraryProvider(_apple).overrideWith(() => apple),
        spotifySongsProvider.overrideWithValue(
          songs = SpotifySongs(
            samples: false,
            talk: <T>(_) =>
                throw const ServiceException(ServiceProblem.signedOut),
            run: (_, _) async => const {'status': 'signed_out'},
          ),
        ),
        serviceBrowserProvider.overrideWithValue((page) async {
          opened.add(page);
          return true;
        }),
      ],
    );
    await settleCoda(tester);
  }

  Future<void> tapRow(WidgetTester tester, String text) async {
    final row = find.text(text);
    if (row.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        row,
        120,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(row);
    await settleCoda(tester);
    await tester.tap(row);
    await settleCoda(tester);
  }

  testWidgets('songs play with Spotify once that is turned on', (tester) async {
    await pump(tester, const AccountsPage(), playsSongs: true);
    await tapRow(tester, 'Stream with Spotify Premium');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AccountsPage)),
    );
    expect(container.read(settingsProvider).streamingServices, ['spotify']);
    expect(container.read(songAccountsProvider), [songs]);
    expect(find.text('Connect Spotify again to stream from it'), findsNothing);

    await expectLater(
      songs.open(
        PlayableMedia.streamedFromTrack(_song),
        quality: '',
        requestId: 'request',
      ),
      throwsA(isA<SongStreamException>()),
    );
    await settleCoda(tester);
    await tapRow(tester, 'Connect Spotify again to stream from it');
    expect(find.text('Sign In'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await settleCoda(tester);

    await tapRow(tester, 'Stream with Spotify Premium');
    expect(container.read(songAccountsProvider), isEmpty);
    expect(songs.problem.value, isNull);
  });

  testWidgets('an app of the own at Spotify plays no songs', (tester) async {
    await pump(tester, const AccountsPage());
    expect(find.text('Disconnect Spotify'), findsOneWidget);
    expect(find.text('Stream with Spotify Premium'), findsNothing);
  });

  testWidgets('Spotify takes a free account, by browser or by code', (
    tester,
  ) async {
    await pump(tester, const AccountsPage(), connected: false);
    await tapRow(tester, 'Connect Spotify');
    await tapRow(tester, 'Sign In');
    expect(spotify.calls, ['spotify null']);
    await tapRow(tester, 'Cancel');

    await tapRow(tester, 'Connect Spotify');
    await tapRow(tester, 'Use a Code');
    expect(spotify.calls, ['spotify null', 'code']);
    expect(find.text('Asking Spotify for a code...'), findsOneWidget);
    spotify.bringCode();
    await settleCoda(tester);
    expect(find.text('Your code: ABCDEF'), findsOneWidget);
    await tapRow(tester, 'Your code: ABCDEF');
    expect(opened, [Uri.parse('https://spotify.com/pair?code=ABCDEF')]);
    await tapRow(tester, 'Cancel');
    expect(find.text('Your code: ABCDEF'), findsNothing);
  });

  testWidgets('Spotify takes the Client ID of an app of the own', (
    tester,
  ) async {
    await pump(tester, const AccountsPage(), connected: false);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tapRow(tester, 'Connect Spotify');
    await tapRow(tester, 'Use Your Own Spotify App');
    await tester.tap(find.byTooltip('Copy'));
    await settleCoda(tester);
    expect(copied, 'coda-music://spotify');

    final field = find.byType(EditableText).last;
    await tester.enterText(field, 'nonsense');
    await tester.pump();
    expect(find.text('A Client ID has 32 letters and digits.'), findsOneWidget);
    await tester.tap(find.text('Save'), warnIfMissed: false);
    await tester.pump();
    expect(spotify.calls, isEmpty);

    await tester.enterText(field, 'A1' * 16);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await settleCoda(tester);
    expect(spotify.calls, ['spotify ${'a1' * 16}']);
    expect(
      find.text('Allow access in your browser, then come back to Coda.'),
      findsOneWidget,
    );
    await tapRow(tester, 'Cancel');
    expect(
      find.text('Allow access in your browser, then come back to Coda.'),
      findsNothing,
    );
  });

  testWidgets('Apple Music takes the media user token, on a small screen too', (
    tester,
  ) async {
    await pump(
      tester,
      const AccountsPage(),
      connected: false,
      size: codaKompakt,
      paper: true,
    );
    await tapRow(tester, 'Connect Apple Music');
    final field = find.byType(EditableText).last;
    await tester.ensureVisible(field);
    await tester.enterText(field, 'media-user-token=${'Ab1+' * 15}==;');
    await settleCoda(tester);
    await tester.ensureVisible(find.text('Save'));
    await settleCoda(tester);
    await tester.tap(find.text('Save'));
    await settleCoda(tester);
    expect(apple.calls, ['token media-user-token=${'Ab1+' * 15}==;']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an account can be read again and signed out', (tester) async {
    await pump(tester, const AccountsPage());
    expect(find.text('3 playlists, 1 album, 1 artist'), findsWidgets);
    final sync = find.text('Sync Now').first;
    await tester.ensureVisible(sync);
    await settleCoda(tester);
    await tester.tap(sync);
    expect(spotify.calls, ['sync']);
    await tapRow(tester, 'Disconnect Spotify');
    await tester.tap(find.text('Cancel'));
    await settleCoda(tester);
    expect(spotify.calls, ['sync']);
    await tapRow(tester, 'Disconnect Spotify');
    await tester.tap(find.text('Keep Playlists'));
    await settleCoda(tester);
    await tapRow(tester, 'Disconnect Spotify');
    await tester.tap(find.text('Remove Playlists'));
    await settleCoda(tester);
    expect(spotify.calls, ['sync', 'out false', 'out true']);
  });

  testWidgets('a sign-in that ran out can be renewed in place', (tester) async {
    await pump(tester, const AccountsPage(), problem: ServiceProblem.signedOut);
    await tapRow(tester, 'Connect Apple Music');
    expect(find.byType(EditableText), findsOneWidget);
  });

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('View and sort'));
    await settleCoda(tester);
  }

  testWidgets('a service opens on three shelves, each leading to its page', (
    tester,
  ) async {
    await pump(tester, const ServiceLibraryScreen(service: _spotify));
    expect(find.byType(CodaCoverShelf), findsNWidgets(3));
    expect(find.byType(CodaListRow), findsNothing);
    for (final (title, section) in [
      ('PLAYLISTS', ServiceSection.playlists),
      ('ALBUMS', ServiceSection.albums),
      ('ARTISTS', ServiceSection.artists),
    ]) {
      await tester.tap(find.text(title));
      await settleCoda(tester);
      final page = tester.widget<ServiceSectionScreen>(
        find.byType(ServiceSectionScreen),
      );
      expect((page.service, page.section), (_spotify, section));
      Navigator.of(tester.element(find.byType(ServiceSectionScreen))).pop();
      await settleCoda(tester);
    }
  });

  testWidgets('the playlists of a service say how each one stands', (
    tester,
  ) async {
    await pump(
      tester,
      const ServiceSectionScreen(
        service: _spotify,
        section: ServiceSection.playlists,
      ),
    );
    expect(find.text('4 songs'), findsOneWidget);
    expect(find.text('Not in the Library'), findsOneWidget);
    expect(find.text('Spotify does not share its songs'), findsOneWidget);
    await tester.tap(find.text('Gone'));
    await settleCoda(tester);
    await tester.tap(find.text('Add'));
    await settleCoda(tester);
    expect(spotify.calls, ['back gone']);
  });

  testWidgets('a playlist without a picture there shows its cover here', (
    tester,
  ) async {
    await pump(
      tester,
      const ServiceSectionScreen(
        service: _spotify,
        section: ServiceSection.playlists,
      ),
      cover: '/covers/drawn.jpg',
    );
    final covers = tester.widgetList<LocalOrNetworkCoverImage>(
      find.byType(LocalOrNetworkCoverImage),
    );
    expect(covers.map((cover) => cover.url), ['/covers/drawn.jpg']);
  });

  testWidgets('a sync says what it is reading and shows what came', (
    tester,
  ) async {
    const page = ServiceLibraryScreen(service: _apple);
    for (final (step, total, text) in const [
      (ServiceStep.playlists, 150, 'Reading your library: 5 of 150 playlists'),
      (ServiceStep.albums, 812, 'Reading your library: 5 of 812 albums'),
      (ServiceStep.artists, 340, 'Reading your library: 5 of 340 artists'),
      (
        ServiceStep.albumSongs,
        812,
        'Reading the songs of your albums: 5 of 812',
      ),
      // Not every service says how many there are.
      (ServiceStep.artists, 0, 'Reading your library...'),
    ]) {
      await pump(tester, page, syncing: (step, 5, total));
      expect(find.text(text), findsOneWidget);
      expect(find.text('Blue'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the button in the bar chooses list or grid and the order', (
    tester,
  ) async {
    const page = ServiceSectionScreen(
      service: _spotify,
      section: ServiceSection.playlists,
    );
    List<String> names() =>
        [
          for (final name in ['Gone', 'Here', 'Theirs']) name,
        ]..sort((a, b) {
          final first = tester.getTopLeft(find.text(a));
          final second = tester.getTopLeft(find.text(b));
          final line = first.dy.compareTo(second.dy);
          return line != 0 ? line : first.dx.compareTo(second.dx);
        });
    await pump(tester, page);
    expect(find.byType(CodaListRow), findsNWidgets(3));
    expect(names(), ['Here', 'Gone', 'Theirs']);

    await openMenu(tester);
    // Without dates it is the order of the service.
    expect(find.text('Spotify order'), findsOneWidget);
    expect(find.text('Recently Added'), findsNothing);
    await tester.tap(find.text('Title (Z-A)'));
    await settleCoda(tester);
    expect(names(), ['Theirs', 'Here', 'Gone']);

    await openMenu(tester);
    // One switch for the layout, set apart from the orders by a heavy bar.
    final layout = find.byType(CodaSegmentedControl);
    expect(tester.widget<CodaSegmentedControl>(layout).selectedIndex, 0);
    final bar = find.byKey(const ValueKey('coda-menu-heavy-bar'));
    expect(bar, findsOneWidget);
    expect(
      tester.getTopLeft(bar).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(layout).dy),
    );
    expect(
      tester.getBottomLeft(bar).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text('Spotify order')).dy),
    );
    await tester.tap(find.text('Grid'));
    await settleCoda(tester);
    expect(find.byType(CodaListRow), findsNothing);
    expect(find.byType(CodaCoverTile), findsNWidgets(3));
    expect(names(), ['Theirs', 'Here', 'Gone']);

    // Both are kept, for this page alone.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('service_view_spotify_playlists'), 'grid nameDesc');
    expect(prefs.getString('service_view_appleMusic_playlists'), isNull);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, page);
    expect(find.byType(CodaCoverTile), findsNWidgets(3));
    expect(names(), ['Theirs', 'Here', 'Gone']);
  });

  test('what is kept at a service sorts by what is known of it', () {
    ServiceAlbum album(String name, String artist, String year, [int? day]) =>
        ServiceAlbum(
          id: name,
          name: name,
          artist: artist,
          year: year,
          added: day == null ? null : DateTime(2026, 1, day),
        );
    final albums = [
      album('blue', 'Joni', '1971', 2),
      album('Red', 'Ann', '2012'),
      album('Abbey', 'joni', '', 9),
      album('Lost', 'Bea', '1999', 5),
    ];
    String by(ServiceSort sort) =>
        [for (final row in sortServiceAlbums(albums, sort)) row.name].join(' ');
    expect(by(ServiceSort.own), 'Abbey Lost blue Red');
    expect(by(ServiceSort.nameAsc), 'Abbey blue Lost Red');
    expect(by(ServiceSort.nameDesc), 'Red Lost blue Abbey');
    expect(by(ServiceSort.artist), 'Red Lost Abbey blue');
    // No year comes last either way.
    expect(by(ServiceSort.newest), 'Red Lost blue Abbey');
    expect(by(ServiceSort.oldest), 'blue Lost Red Abbey');

    const playlists = [
      ServicePlaylist(id: '1', name: 'b', count: 3),
      ServicePlaylist(id: '2', name: 'a', count: 90, keys: ['x']),
      ServicePlaylist(id: '3', name: 'C', count: 7),
    ];
    String lists(ServiceSort sort) => [
      for (final row in sortServicePlaylists(playlists, sort)) row.name,
    ].join(' ');
    expect(lists(ServiceSort.own), 'b a C');
    expect(lists(ServiceSort.nameAsc), 'a b C');
    // By the songs that came, not by what the service counted.
    expect(lists(ServiceSort.mostSongs), 'C b a');
  });

  testWidgets('the Library has a row and shelves for a service', (
    tester,
  ) async {
    Widget library(MornyeLibraryPage page) => Scaffold(
      body: MornyeLibraryScreen(page: page, onOpenSection: (_) {}),
    );
    await pump(tester, library(MornyeLibraryPage.overview));
    expect(find.text('Spotify'), findsOneWidget);
    expect(find.text('Apple Music'), findsOneWidget);
    // Each looks as the sections above it: a drawing, and an arrow at the end.
    final sections = find.widgetWithText(MornyeLibrarySectionRow, 'Albums');
    Finder arrow(Finder row) => find.descendant(
      of: row,
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.icon == Icons.chevron_right,
      ),
    );
    for (final name in ['Spotify', 'Apple Music']) {
      final row = find.widgetWithText(MornyeLibrarySectionRow, name);
      expect(
        find.descendant(of: row, matching: find.byType(ServiceGlyph)),
        findsOneWidget,
      );
      expect(
        tester.getCenter(arrow(row)).dx,
        moreOrLessEquals(tester.getCenter(arrow(sections)).dx),
      );
    }
    // Opening the Library is what brings it up to date.
    expect(spotify.calls, ['refresh']);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, library(MornyeLibraryPage.albums), twins: true);
    // The one album of the second is among those of the first.
    expect(find.text('FROM APPLE MUSIC'), findsOneWidget);
    expect(find.text('FROM SPOTIFY'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, library(MornyeLibraryPage.overview), connected: false);
    expect(find.text('Spotify'), findsNothing);
    expect(find.text('Apple Music'), findsNothing);
  });

  testWidgets('what two services have shows once, and at each of them whole', (
    tester,
  ) async {
    Widget library(MornyeLibraryPage page) => Scaffold(
      body: MornyeLibraryScreen(page: page, onOpenSection: (_) {}),
    );
    await pump(tester, library(MornyeLibraryPage.albums), twins: true);
    expect(find.text('Red'), findsOneWidget);
    expect(find.text('Blue - Single'), findsOneWidget);
    expect(find.text('Blue'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, library(MornyeLibraryPage.artists), twins: true);
    expect(find.text('ANN'), findsOneWidget);
    expect(find.text('Ann'), findsNothing);

    // The page of all from the Library says where the rest is.
    await tester.pumpWidget(const SizedBox());
    await pump(
      tester,
      const ServiceSectionScreen(
        service: _spotify,
        section: ServiceSection.albums,
        distinct: true,
      ),
      twins: true,
    );
    expect(find.text('Blue'), findsNothing);
    expect(find.text('1 more is also in Apple Music'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await pump(
      tester,
      const ServiceSectionScreen(
        service: _spotify,
        section: ServiceSection.albums,
      ),
      twins: true,
    );
    expect(find.text('Blue'), findsOneWidget);
    expect(find.textContaining('also in'), findsNothing);
  });

  testWidgets(
    'the page of a playlist two services have switches between them',
    (tester) async {
      await pump(
        tester,
        LibraryTracksFolderScreen(
          mode: LibraryTracksFolderMode.playlist,
          playlistId: _apple.localPlaylistId('here'),
        ),
        twins: true,
      );
      expect(find.text('Apple Song'), findsOneWidget);
      final control = tester.widget<CodaSegmentedControl>(
        find.byType(CodaSegmentedControl),
      );
      expect(control.labels, ['Apple Music', 'Spotify']);
      expect(control.selectedIndex, 0);

      await tester.tap(find.text('Spotify').first);
      await settleCoda(tester);
      expect(find.text('First Song'), findsOneWidget);
      expect(find.text('Apple Song'), findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryTracksFolderScreen)),
      );
      // The Library lists that version from then on.
      expect(container.read(hiddenPlaylistsProvider), {
        _apple.localPlaylistId('here'),
      });

      // One that a single service has shows no switch.
      await tester.pumpWidget(const SizedBox());
      await pump(
        tester,
        LibraryTracksFolderScreen(
          mode: LibraryTracksFolderMode.playlist,
          playlistId: _spotify.localPlaylistId('here'),
        ),
      );
      expect(find.byType(CodaSegmentedControl), findsNothing);
    },
  );

  testWidgets('an album of a service opens again without its songs at hand', (
    tester,
  ) async {
    // As from the recently opened ones, which keep no songs.
    await pump(
      tester,
      const AlbumScreen(albumId: 'spotify:album:1', albumName: 'Blue'),
    );
    expect(find.text('First Song'), findsOneWidget);
  });
}
