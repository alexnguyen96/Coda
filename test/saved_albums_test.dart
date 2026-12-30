import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/services/saved_albums_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

List<Track> _songs(String album, int count) => [
  for (var i = 1; i <= count; i++)
    Track(
      id: '$album-$i',
      name: 'Song $i',
      artistName: 'Example Artist',
      albumName: album,
      duration: 180,
      releaseDate: '2024-05-01',
      source: 'example-a',
    ),
];

SavedAlbum _album(String name, {int day = 1, String? source = 'example-a'}) =>
    SavedAlbum.of(
      id: name,
      source: source,
      name: name,
      artist: 'Example Artist',
      cover: 'https://example.com/$name.jpg',
      tracks: _songs(name, 2),
      added: DateTime(2026, 1, day),
    );

void main() {
  sqfliteFfiInit();
  late Database db;
  late SavedAlbumsStore store;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    store = SavedAlbumsStore(open: () async => db);
  });
  tearDown(() => db.close());

  test('an album is kept with its songs, the newest first', () async {
    expect(await store.albums(), isEmpty);
    await store.save(_album('Older'), _songs('Older', 2));
    await store.save(_album('Newer', day: 2), _songs('Newer', 3));

    final albums = await store.albums();
    expect([for (final album in albums) album.name], ['Newer', 'Older']);
    expect(albums.last.toJson(), _album('Older').toJson());
    expect(albums.last.year, '2024');
    expect(albums.last.count, 2);
    final songs = await store.tracks(albums.first.key);
    expect([for (final song in songs) song.name], [
      'Song 1',
      'Song 2',
      'Song 3',
    ]);
    expect(songs.first.source, 'example-a');
    expect(await store.tracks('example-a:Missing'), isEmpty);
  });

  test('saving again replaces the album, removing takes its songs', () async {
    await store.save(_album('Same'), _songs('Same', 2));
    await store.save(_album('Same', day: 3), _songs('Same', 4));
    expect(await store.albums(), hasLength(1));
    expect(await store.tracks(_album('Same').key), hasLength(4));

    await store.remove(_album('Same').key);
    expect(await store.albums(), isEmpty);
    expect(await store.tracks(_album('Same').key), isEmpty);
  });

  test('a backup brings the albums back beside those that are here', () async {
    expect(await store.exportJson(), isNull);
    await store.save(_album('First'), _songs('First', 2));
    await store.save(_album('Second', day: 2), _songs('Second', 1));
    final saved = (await store.exportJson())!;

    await store.remove(_album('First').key);
    await store.remove(_album('Second').key);
    await store.save(_album('Third', day: 3), _songs('Third', 1));
    await store.restoreFromBackup(saved);

    expect(
      [for (final album in await store.albums()) album.name],
      ['Third', 'Second', 'First'],
    );
    expect(await store.tracks(_album('First').key), hasLength(2));
  });

  test('a damaged backup changes nothing', () async {
    await store.save(_album('First'), _songs('First', 2));
    for (final saved in [
      'nonsense',
      '{}',
      '[1, {"id": ""}, {"id": "a", "name": "No songs"}]',
    ]) {
      await store.restoreFromBackup(saved);
      expect(await store.albums(), hasLength(1), reason: saved);
    }
  });

  test('an album is the same one however its page was opened', () {
    expect(
      onlineCollectionKey('example-a:42', 'example-a'),
      onlineCollectionKey('42', 'example-a'),
    );
    expect(
      onlineCollectionKey('42', 'example-a'),
      isNot(onlineCollectionKey('42', 'example-b')),
    );
    expect(onlineCollectionKey('42', null), ':42');
  });

  test('the provider follows each change in order', () async {
    final container = ProviderContainer(
      overrides: [savedAlbumsStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    final saved = container.read(savedAlbumsProvider.notifier);
    final at = (id: 'example-a:First', source: 'example-a');
    final isSaved = container.listen(albumSavedProvider(at), (_, _) {});
    expect(isSaved.read(), isFalse);

    // Not awaited one by one: the second waits for the first.
    final first = saved.save(_album('First'), _songs('First', 2));
    final second = saved.save(_album('Second', day: 2), _songs('Second', 1));
    await Future.wait([first, second]);
    expect(
      [for (final album in container.read(savedAlbumsProvider)) album.name],
      ['Second', 'First'],
    );
    await container.pump();
    expect(isSaved.read(), isTrue);
    expect(await saved.tracks(_album('First').key), hasLength(2));

    await saved.remove(_album('First').key);
    await container.pump();
    expect(isSaved.read(), isFalse);
  });

  test('a change after one that failed still happens', () async {
    var broken = true;
    final container = ProviderContainer(
      overrides: [
        savedAlbumsStoreProvider.overrideWithValue(
          SavedAlbumsStore(
            open: () async => broken ? throw StateError('busy') : db,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final saved = container.read(savedAlbumsProvider.notifier);
    await expectLater(
      saved.save(_album('First'), _songs('First', 2)),
      throwsStateError,
    );
    broken = false;
    await saved.save(_album('First'), _songs('First', 2));
    expect(container.read(savedAlbumsProvider), hasLength(1));
  });
}
