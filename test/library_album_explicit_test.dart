import 'package:flutter_test/flutter_test.dart';

import 'support/library_paging_fixture.dart';
import 'support/sqlite_process_database.dart';

void main() {
  late SqliteProcessDatabase db;
  setUp(() async => db = await SqliteProcessDatabase.open());
  tearDown(() => db.close());

  test('one explicit song marks its album, wherever it comes from', () async {
    // Each album is both downloaded and scanned.
    final store = await createLibraryPagingFixture(db, albumsPerSource: 4);
    Future<void> mark(String table, String album) => db.rawUpdate(
      'UPDATE $table SET explicit = 1 WHERE album_name = ? '
      'AND track_number = 2',
      [album],
    );
    await mark('library', 'Album 0001');
    await mark('history_db.history', 'Album 0002');

    for (final (source, marked) in [
      (null, ['Album 0001', 'Album 0002']),
      ('local', ['Album 0001']),
      ('downloaded', ['Album 0002']),
    ]) {
      final page = await readLibraryPagingFixture(store, (
        browse: (
          artists: false,
          sort: 'a-z',
          search: '',
          artist: null,
          completeness: null,
          limit: 40,
          source: source,
        ),
        offset: 0,
        cursor: null,
        includeLocal: true,
      ));
      expect(page.entries, isNotEmpty, reason: '$source');
      expect(
        [
          for (final album in page.entries)
            if (album.explicit) album.name,
        ],
        marked,
        reason: '$source',
      );
    }
  });
}
