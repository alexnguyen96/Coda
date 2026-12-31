import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/widgets/desktop/desktop_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _spotify = LibraryService.spotify;
const _apple = LibraryService.appleMusic;

/// A playlist as the Library keeps it before its songs are read.
UserPlaylistCollection _playlist(
  String id,
  String name, {
  Iterable<String> songs = const [],
}) => UserPlaylistCollection(
  id: id,
  name: name,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  tracks: const [],
  tracksLoaded: false,
  trackKeys: songs.toSet(),
);

Iterable<String> _codes(int from, int to) => [
  for (var i = from; i < to; i++) 'isrc:EXAMPLE$i',
];

Iterable<String> _ids(String source, int count) => [
  for (var i = 0; i < count; i++) '$source:$i',
];

String _at(LibraryService service, String id) => service.localPlaylistId(id);

class _Collections extends LibraryCollectionsNotifier {
  _Collections(this._playlists);

  final List<UserPlaylistCollection> _playlists;

  @override
  LibraryCollectionsState build() =>
      LibraryCollectionsState(isLoaded: true, playlists: _playlists);
}

ProviderContainer _container(List<UserPlaylistCollection> playlists) {
  final container = ProviderContainer(
    overrides: [
      libraryCollectionsProvider.overrideWith(() => _Collections(playlists)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Track _track(String name) => Track(
  id: name,
  name: name,
  artistName: 'Ann',
  albumName: 'Blue',
  duration: 100,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('albums', () {
    for (final (one, other) in [
      (('Blue', 'Ann'), ('blue ', 'ANN')),
      (('Blue - Single', 'Ann'), ('Blue', 'Ann')),
      (('Blue - EP', 'Ann'), ('Blue', 'Ann')),
      (('Blue (Deluxe Edition)', 'Ann'), ('Blue [Deluxe]', 'Ann')),
      (('Blue (feat. Bob)', 'Ann'), ('Blue', 'Ann, Bob')),
      (('Blue', 'Ann & Bob'), ('Blue', 'Ann, Bob')),
      (('Blue: Part One', 'Ann'), ('Blue, Part One', 'Ann')),
      (('蓝', '安'), ('蓝', '安')),
      (('!!!', 'Ann'), ('!!!', 'Ann')),
    ]) {
      test('"${one.$1}" by ${one.$2} is "${other.$1}" by ${other.$2}', () {
        expect(
          albumMatchKey(one.$1, one.$2),
          albumMatchKey(other.$1, other.$2),
        );
      });
    }

    for (final (one, other) in [
      (('Blue', 'Ann'), ('Blue', 'Anna')),
      (('Blue', 'Ann'), ('Blue (Deluxe)', 'Ann')),
      (('Blue', 'Ann'), ('Blue 2', 'Ann')),
      (('!!!', 'Ann'), ('???', 'Ann')),
      (('蓝', '安'), ('红', '安')),
    ]) {
      test('"${one.$1}" by ${one.$2} is not "${other.$1}" by ${other.$2}', () {
        expect(
          albumMatchKey(one.$1, one.$2),
          isNot(albumMatchKey(other.$1, other.$2)),
        );
      });
    }

    test('of one name are told apart by their songs, else by the year', () {
      AlbumFacts album(String year, [List<String> songs = const []]) =>
          (year: year, tracks: [for (final song in songs) _track(song)]);
      expect(sameAlbum(album('1999'), album('2000')), isTrue);
      expect(sameAlbum(album('1999'), album('2005')), isFalse);
      expect(sameAlbum(album(''), album('2005')), isTrue);
      // A reissue keeps the songs and gets another year.
      expect(
        sameAlbum(
          album('1999', ['One', 'Two (feat. Bob)']),
          album('2019', ['one', 'Two', 'Three', 'Four']),
        ),
        isTrue,
      );
      expect(
        sameAlbum(album('1999', ['One', 'Two']), album('1999', ['Three'])),
        isFalse,
      );
    });

    test('each stands for one of the other service at most', () {
      final repeated = repeatedItems<(String, int)>([
        [('a', 1), ('b', 1)],
        [('a', 2), ('a', 3), ('c', 2)],
      ], keyOf: (item) => item.$1);
      expect(repeated, {('a', 2)});
    });
  });

  group('playlists', () {
    test('of one name are the same with songs in common', () {
      final twins = playlistTwins([
        _playlist(_at(_spotify, '1'), 'Road Trip', songs: _codes(0, 20)),
        _playlist(_at(_apple, '1'), 'road trip', songs: _codes(4, 22)),
        // Another list under the same name.
        _playlist(_at(_spotify, '2'), 'Chill', songs: _codes(30, 50)),
        _playlist(_at(_apple, '2'), 'Chill', songs: _codes(60, 80)),
        _playlist(_at(_apple, '3'), 'Only here', songs: _codes(0, 20)),
      ]);
      expect(twins, [
        {_apple: _at(_apple, '1'), _spotify: _at(_spotify, '1')},
      ]);
    });

    test('without codes go by how many songs there are', () {
      List<PlaylistTwins> of(int spotify, int apple) => playlistTwins([
        _playlist(_at(_spotify, '1'), 'Mix', songs: _ids('a', spotify)),
        _playlist(_at(_apple, '1'), 'Mix', songs: _ids('b', apple)),
      ]);
      expect(of(40, 35), hasLength(1));
      expect(of(40, 12), isEmpty);
      // Its songs may not have been read yet.
      expect(of(40, 0), hasLength(1));
    });

    test('the closest ones pair where a service has a name twice', () {
      final twins = playlistTwins([
        _playlist(_at(_spotify, 'x'), 'Mix', songs: _codes(0, 10)),
        _playlist(_at(_spotify, 'y'), 'Mix', songs: _codes(4, 14)),
        _playlist(_at(_apple, '1'), 'Mix', songs: _codes(4, 14)),
      ]);
      expect(twins, [
        {_apple: _at(_apple, '1'), _spotify: _at(_spotify, 'y')},
      ]);
    });

    test("the person's own always show", () {
      expect(
        playlistTwins([
          _playlist('pl_1', 'Mix', songs: _codes(0, 10)),
          _playlist(_at(_apple, '1'), 'Mix', songs: _codes(0, 10)),
        ]),
        isEmpty,
      );
    });
  });

  group('the Library', () {
    final both = [
      _playlist(_at(_spotify, '1'), 'Mix', songs: _codes(0, 10)),
      _playlist(_at(_apple, '1'), 'Mix', songs: _codes(0, 10)),
      _playlist(_at(_spotify, '2'), 'Chill', songs: _codes(20, 30)),
      _playlist(_at(_apple, '2'), 'Chill', songs: _codes(20, 30)),
      _playlist('pl_1', 'Own'),
    ];
    List<String> shown(ProviderContainer container) => [
      for (final playlist in container.read(shownPlaylistsProvider))
        playlist.id,
    ];

    test('shows Apple Music unless another is chosen, and keeps it', () async {
      final first = _container(both);
      expect(shown(first), [_at(_apple, '1'), _at(_apple, '2'), 'pl_1']);
      expect(
        first.read(desktopSidebarPlaylistsProvider),
        hasLength(3),
        reason: 'the sidebar lists the same',
      );
      // What is left out is still found, as by a pin on Home.
      expect(
        first
            .read(shownCollectionsProvider)
            .playlistById(_at(_spotify, '1'))
            ?.name,
        'Mix',
      );

      final source = first.read(playlistSourceProvider.notifier);
      await source.useEverywhere(_spotify);
      expect(shown(first), [_at(_spotify, '1'), _at(_spotify, '2'), 'pl_1']);
      final twins = first.read(playlistTwinsProvider);
      await source.pick(_at(_apple, '2'), twins.last);
      expect(shown(first), [_at(_spotify, '1'), _at(_apple, '2'), 'pl_1']);

      final second = _container(both)..read(playlistSourceProvider);
      await pumpEventQueue();
      expect(shown(second), [_at(_spotify, '1'), _at(_apple, '2'), 'pl_1']);

      // The switch for all takes the single choices along.
      await second.read(playlistSourceProvider.notifier).useEverywhere(_apple);
      expect(shown(second), [_at(_apple, '1'), _at(_apple, '2'), 'pl_1']);
    });

    test(
      'shows the version with songs until the empty one is picked',
      () async {
        final container = _container([
          _playlist(_at(_spotify, '1'), 'Mix', songs: _codes(0, 10)),
          _playlist(_at(_apple, '1'), 'Mix'),
        ]);
        expect(shown(container), [_at(_spotify, '1')]);
        await container
            .read(playlistSourceProvider.notifier)
            .pick(
              _at(_apple, '1'),
              container.read(playlistTwinsProvider).single,
            );
        expect(shown(container), [_at(_apple, '1')]);
      },
    );

    test('a deleted playlist takes its hidden version along', () {
      final twins = _container(both).read(playlistTwinsProvider);
      expect(withHiddenVersions([_at(_apple, '1'), 'pl_1'], twins), {
        _at(_apple, '1'),
        _at(_spotify, '1'),
        'pl_1',
      });
    });

    for (final saved in ['{', '[1]', '{"service":"elsewhere","picked":[1]}']) {
      test('the choice "$saved" falls back quietly', () async {
        SharedPreferences.setMockInitialValues({
          PlaylistSourceNotifier.prefsKey: saved,
        });
        final container = _container(both)..read(playlistSourceProvider);
        await pumpEventQueue();
        expect(shown(container), [_at(_apple, '1'), _at(_apple, '2'), 'pl_1']);
        await container
            .read(playlistSourceProvider.notifier)
            .restoreFromBackup(saved);
        expect(shown(container).first, _at(_apple, '1'));
      });
    }

    test('a backup brings the choice back', () async {
      final container = _container(both);
      await container
          .read(playlistSourceProvider.notifier)
          .restoreFromBackup('{"service":"spotify","picked":[]}');
      expect(shown(container).first, _at(_spotify, '1'));
    });
  });
}
