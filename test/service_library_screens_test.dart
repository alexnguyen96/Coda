import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/mornye_library_screen.dart';
import 'package:mornye/screens/service_library_screen.dart';
import 'package:mornye/screens/settings/accounts_page.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';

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
  Future<ServiceAlbum?> album(String id) async =>
      _library.albums.where((album) => album.id == id).firstOrNull;
}

void main() {
  setUpCoda();
  late _Account spotify;
  late _Account apple;
  final opened = <Uri>[];

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    bool connected = true,
    ServiceProblem? problem,
    Size size = codaPhone,
    bool paper = false,
  }) async {
    _Account account(LibraryService service) => _Account(
      service,
      connected
          ? ServiceLibraryState(
              loaded: true,
              user: 'ann@home',
              library: _library,
              problem: problem,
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
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            tracks: const [],
          ),
        ],
      ),
      overrides: [
        serviceLibraryProvider(_spotify).overrideWith(() => spotify),
        serviceLibraryProvider(_apple).overrideWith(() => apple),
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

  testWidgets('the page of a service says how each playlist stands', (
    tester,
  ) async {
    await pump(tester, const ServiceLibraryScreen(service: _spotify));
    expect(find.text('4 songs'), findsOneWidget);
    expect(find.text('Not in the Library'), findsOneWidget);
    expect(find.text('Spotify does not share its songs'), findsOneWidget);
    await tester.tap(find.text('Gone'));
    await settleCoda(tester);
    await tester.tap(find.text('Add'));
    await settleCoda(tester);
    expect(spotify.calls, ['back gone']);
    expect(find.text('Blue'), findsOneWidget);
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
    // Opening the Library is what brings it up to date.
    expect(spotify.calls, ['refresh']);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, library(MornyeLibraryPage.albums));
    expect(find.text('FROM SPOTIFY'), findsOneWidget);
    expect(find.text('Blue'), findsNWidgets(2));

    await tester.pumpWidget(const SizedBox());
    await pump(tester, library(MornyeLibraryPage.overview), connected: false);
    expect(find.text('Spotify'), findsNothing);
    expect(find.text('Apple Music'), findsNothing);
  });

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
