import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:mornye/models/library_database_models.dart';
import 'package:mornye/services/album_completeness.dart';
import 'package:mornye/services/library_queue_store.dart';
import 'package:mornye/services/sqlite_helpers.dart' as sqlite;

import 'support/counting_list.dart';
import 'support/recording_database.dart';

// Whitespace outside literals is insignificant, and no literal in the queue
// SQL contains a whitespace run.
String _normalized(String sql) => sql.replaceAll(RegExp(r'\s+'), ' ').trim();

class _RecordingDatabase extends RecordingDatabase<String> {
  _RecordingDatabase()
    : super(
        (sql, arguments) => '${_normalized(sql)}\n${jsonEncode(arguments)}',
      );
}

class _ReadOnlyError extends DatabaseException {
  _ReadOnlyError() : super('readonly database');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReadOnlyDatabase extends _RecordingDatabase {
  final cursor = _PlaybackCursor();
  int? bufferSize;

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    throw _ReadOnlyError();
  }

  @override
  Future<QueryCursor> rawQueryCursor(
    String sql,
    List<Object?>? arguments, {
    int? bufferSize,
  }) async {
    this.bufferSize = bufferSize;
    queries.add(_normalized(sql));
    return cursor;
  }
}

class _PlaybackCursor implements QueryCursor {
  int position = -1;
  int closes = 0;

  @override
  Map<String, Object?> get current => {
    'file_path': position == 1 ? '  ' : '/song-$position.flac',
    'id': position,
  };

  @override
  Future<bool> moveNext() async => ++position < 1500;

  @override
  Future<void> close() async {
    closes++;
  }
}

const _sortModes = [
  'latest',
  'oldest',
  'a-z',
  'z-a',
  'artist-asc',
  'artist-desc',
  'album-asc',
  'album-desc',
  'release-oldest',
  'release-newest',
  'genre-asc',
  'genre-desc',
  'size-asc',
  'size-desc',
  'unknown-sort',
];

const _cursor4 = QueueLibraryDbCursor(['c0', 'c1', 2, 'c3']);
const _cursor5 = QueueLibraryDbCursor(['c0', 1, 'c2', 'c3', 'c4']);

final _filters =
    <String, QueueLibraryDbQuery Function(String, QueueLibraryDbCursor?)>{
      'default': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor),
      'source-downloaded': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        source: 'downloaded',
      ),
      'source-local': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, source: 'local'),
      'source-other': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, source: 'other'),
      'no-local': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        includeLocal: false,
      ),
      'no-local-source-local': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        includeLocal: false,
        source: 'local',
      ),
      'singles': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        filterMode: 'singles',
      ),
      'singles-downloaded': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        filterMode: 'singles',
        source: 'downloaded',
      ),
      'search': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        searchQuery: ' Hello_50% \\ World ',
      ),
      'album-artist': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        albumArtist: 'Some Artist',
      ),
      'quality-hires': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        quality: ' HiRes ',
      ),
      'quality-cd': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, quality: 'cd'),
      'quality-lossy': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, quality: 'lossy'),
      'format-m4a': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, format: 'M4A'),
      'format-unknown': (sort, cursor) =>
          QueueLibraryDbQuery(sortMode: sort, cursor: cursor, format: 'x_y%'),
      for (final metadata in [
        'complete',
        'missing-any',
        'missing-year',
        'missing-genre',
        'missing-album-artist',
        'missing-track-number',
        'missing-disc-number',
        'missing-artist',
        'incorrect-isrc-format',
        'missing-isrc',
        'missing-label',
        'missing-lyrics',
        'has-replaygain',
        'missing-replaygain',
        'incomplete-album',
        'unknown-album-completeness',
        'unknown-metadata',
      ])
        'metadata-$metadata': (sort, cursor) => QueueLibraryDbQuery(
          sortMode: sort,
          cursor: cursor,
          metadata: metadata,
        ),
      'single-track-albums': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        includeSingleTrackAlbums: true,
      ),
      'single-track-albums-incomplete': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        includeSingleTrackAlbums: true,
        metadata: 'incomplete-album',
      ),
      'combined': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        source: 'downloaded',
        filterMode: 'singles',
        searchQuery: 'hello',
        albumArtist: 'Some Artist',
        quality: 'hires',
        format: 'flac',
        metadata: 'missing-genre',
        limit: 7,
        offset: 21,
      ),
      'combined-local': (sort, cursor) => QueueLibraryDbQuery(
        sortMode: sort,
        cursor: cursor,
        source: 'local',
        filterMode: 'singles',
        searchQuery: 'hello',
        albumArtist: 'Some Artist',
        quality: 'cd',
        format: 'ogg',
        metadata: 'unknown-album-completeness',
        limit: 7,
        offset: 21,
      ),
    };

/// SHA-256 of the normalized SQL and bound arguments of every query each case
/// issues. Captured from 3dcbae367 before changing full queue reads. A
/// mismatch means the Library order, filter or paging SQL changed.
const _expectedDigests = <String, String>{
  'sort:latest':
      'd4fec35e012058b205d7f0de7c7abbfe9a0efc18edac6bc3fd2fc045c92caf93',
  'sort:oldest':
      'f738e009908a380098f4812cfc87c067dbf02780290905e792f9825cab0075df',
  'sort:a-z':
      '49e2632c2ebf3304b96e888d9ca03b8a785bacb33afadbee9bf6ee19e73c2cd3',
  'sort:z-a':
      '38f014bbcb477c32f82e4b55a322298a5cf3b9780886870765f1015fa9129c9e',
  'sort:artist-asc':
      '2e27557e1ee209a515a44d4b73590d5810af3101c06ebdf2235b56a8f3495bbf',
  'sort:artist-desc':
      '2f69ffffcd72b3937d6444642825e80ca97309f18ec781b7a2490ddfe7d8dc93',
  'sort:album-asc':
      'fe5e53590730dbde4102713d82f10152ff6fa68bbfc56ca45f176da18e54bdd8',
  'sort:album-desc':
      '5ab818cdfc0116bb8e85e7326cbfd6292c4994d488228c935063d959cdd754d9',
  'sort:release-oldest':
      '6a5128443a0f4a9e227eb0c0714b3335276692d8a6376e74074e2f978e41ac69',
  'sort:release-newest':
      '1165b0877a006849f6ba2db57a69e27c65d96daf84062d91eefc056a30ebbfb1',
  'sort:genre-asc':
      '1196282379c41af2697620d04343c3cdf4576aa9ff0d5f7ee993b8162c965e26',
  'sort:genre-desc':
      '5732d2597b26d46d8abb02d6f37883536ca98a1e27709357891cf85c0afa432a',
  'sort:size-asc':
      'fa49e9a401cd1d53afef5cef5bbb4b1ec87944fe439ff5332a099bb85053fa05',
  'sort:size-desc':
      '597b8ae0b472f036133db17ed07619b87bd6111b8e3e18444a8b45331b75cf06',
  'sort:unknown-sort':
      'd4fec35e012058b205d7f0de7c7abbfe9a0efc18edac6bc3fd2fc045c92caf93',
  'filter:default':
      '62baaae55b9fbc174253a43fc02ae526198391e4f529d64e1598837cc8b06418',
  'filter:source-downloaded':
      '9bf0e07e147dff2070cfedfbc6c87e0aeab6f675b159c33733c85e332c188fbd',
  'filter:source-local':
      '94308f1f82291a54d13025fa9fac116955eed5ca81eb72771201eaaf4eee55d5',
  'filter:source-other':
      '1bf7b82d1299f6b31ee1f277b015fe6be1920df72e7c0e5ce9f2aa1a7b31a4c9',
  'filter:no-local':
      '9bf0e07e147dff2070cfedfbc6c87e0aeab6f675b159c33733c85e332c188fbd',
  'filter:no-local-source-local':
      'b46230b4af0601ee8f1e5cbefaee481fc39a434153a5e12d76ed37368bd6272d',
  'filter:singles':
      'b9d80af4f2698b005f2fa93b175473d60132f17626d7b6851128ed552faa7699',
  'filter:singles-downloaded':
      'd1fbe25a29ee9664474ddf58faa98d501a30d271a1dc696bfa7b55ff55b6dbb0',
  'filter:search':
      'b795a887b8fa77f9562e6393e08dbecb81457e8e550699812dc3d8bfbbf71cca',
  'filter:album-artist':
      '74b4ada75d803691308d1b7d74a8767d0de763a7910fb2629ad49807e9e3751f',
  'filter:quality-hires':
      'b4fead87f04f505a7c8f2d61848c9975d9084cff5e28bd87e7392bf6bf6ffe1f',
  'filter:quality-cd':
      'a838e7d8b152db2dd3861de67771d016db633e37b17260d69e184b2187cdbbff',
  'filter:quality-lossy':
      '4db620b6ec9d8aaa90925feea024d8461e26d9ebfda90023b560a0b05910728b',
  'filter:format-m4a':
      'c04a0961edc7200edad0ac8c2313fb8ec1aa956c7d9ac641f93fe5bad95c2dfe',
  'filter:format-unknown':
      '3efd6931d2705a993fd255904ac0353d4b483b67248f8b14651fac5864c5f780',
  'filter:metadata-complete':
      'a928d3ef019f06668445da62a11ed80bcdf66f9054e817e834f139c1ce2b4ceb',
  'filter:metadata-missing-any':
      '6edff528bdecccd89322e0aae39ecd7dd28501d276805c515e4da50e8f6d8b22',
  'filter:metadata-missing-year':
      '3f210a588be6a0d83172564f48fcf23f4200989203fd43952b36c7e7f8da4572',
  'filter:metadata-missing-genre':
      'c32cf3496ff5d1de65e31ccae9c36709a665a4bb2b47866d9c7a43737e8d4cd4',
  'filter:metadata-missing-album-artist':
      '07f24f713c96f08a49e54afb62e998aec6ddfbad57d5a53500d6c38c88fe4b4d',
  'filter:metadata-missing-track-number':
      'ad71747bcbc3f248c2cb7d337e17343b370e7c7324dcd719986052aaa47f700f',
  'filter:metadata-missing-disc-number':
      'd8ebb246a50abd2df388e8f5b3c6af144de4a66982eceac509aeceedd529594e',
  'filter:metadata-missing-artist':
      '9f768312e2d4454573e8f3025f3b4e165c94151b68dd9a8ac9e7cef92c98927f',
  'filter:metadata-incorrect-isrc-format':
      'e7ab6efc611b14bed5a3c19fbd17731aa8360650a90f51c2682f4d9903a1b634',
  'filter:metadata-missing-isrc':
      'e6696529c3568aa5145ad1bd5f700bfe1a37c025c8af4cc02ddf3dff1bf9108f',
  'filter:metadata-missing-label':
      '8d516c565316a6364a7488db618d222fda5fa5975fcf91dece9f7449d8512eea',
  'filter:metadata-missing-lyrics':
      '86ee9442dbc21d4b0a02e3995348ce755bf6a36f7479e4b96cb11dc9ae92e578',
  'filter:metadata-has-replaygain':
      '0b46276dc86c66d8a5e4949baafc6eb9045919a550b81b673048abb8221843c6',
  'filter:metadata-missing-replaygain':
      '8f6a60d62fb4566302926d66b41031e3053b446c6dbb1204da6ff791a8002eb3',
  'filter:metadata-incomplete-album':
      '4da063104d835d9bcb749609b302fb1e2a24c383a319965a55086cf827545374',
  'filter:metadata-unknown-album-completeness':
      '70c3e87b6cc7b2240a3dbca69511dbb323e659cfc27ba3236a58c4321811772b',
  'filter:metadata-unknown-metadata':
      'd5f10e786860cbcd37c4c4bdaf38e15ad2296b9ce0488c8c595452e9be00c18a',
  'filter:single-track-albums':
      'aeb5258f6369f60c3f6b347a1e2b02f96505c5670c12f3bc424e69019e0ba8f9',
  'filter:single-track-albums-incomplete':
      '4da063104d835d9bcb749609b302fb1e2a24c383a319965a55086cf827545374',
  'filter:combined':
      'be778dca1db7205c2649931ee1af15242fa6ece02706029afd67953c5ac49999',
  'filter:combined-local':
      'e811560370871b82a775959972dff329502a8604b513753a315d24ee55171ec3',
};

/// Each shadow check of the snapshot SQL, with the row check it replaces.
final _rowChecks = {
  for (final includeLocal in [true, false])
    _normalized(
      albumInventorySql(includeLocal: includeLocal, shadowSnapshot: true),
    ): _normalized(
      albumInventorySql(includeLocal: includeLocal),
    ),
  for (final alias in ['l', 'candidate'])
    _normalized(sqlite.libraryNotShadowedSql(alias, snapshot: true)):
        _normalized(sqlite.libraryNotShadowedSql(alias)),
};
final _snapshotSql = <String>[];

/// Also issues the shadow-snapshot SQL, which must equal the pinned SQL once
/// each shadow check is put back to its row check.
Future<String> _digest(
  Future<void> Function(LibraryQueueStore store) issue,
) async {
  final queries = <String>[];
  for (final fts in [false, true]) {
    final db = _RecordingDatabase();
    await issue(LibraryQueueStore(db, historyFts: fts, localFts: fts));
    queries.addAll(db.queries);
    final snapshot = _RecordingDatabase();
    await issue(
      LibraryQueueStore(
        snapshot,
        historyFts: fts,
        localFts: fts,
        shadowSnapshot: true,
      ),
    );
    _snapshotSql.addAll(snapshot.queries);
    expect([
      for (final sql in snapshot.queries)
        _rowChecks.entries.fold(
          sql,
          (sql, check) => sql.replaceAll(check.key, check.value),
        ),
    ], db.queries);
  }
  return sha256.convert(utf8.encode(queries.join('\n---\n'))).toString();
}

void main() {
  test(
    'album filters read genres once per source and bind both queries',
    () async {
      final tags = CountingList([' Jazz ', 'Soul']);
      final db = _RecordingDatabase();
      final store = LibraryQueueStore(db, historyFts: true, localFts: false);
      await store.albumPage(
        QueueLibraryDbQuery(
          genreTags: tags,
          searchQuery: 'Music',
          combineAlbumSources: true,
          includeLocal: true,
        ),
      );
      final args =
          jsonDecode(db.queries.single.split('\n').last) as List<dynamic>;
      expect(args, [
        'jazz',
        'soul',
        '"music"',
        'jazz',
        'soul',
        '"music"',
        'jazz',
        'soul',
        '%music%',
        'jazz',
        'soul',
        '%music%',
        100,
        0,
      ]);
      expect(tags.reads, tags.length * 2);
    },
  );

  group('read-only playback cursor fallback', () {
    late _ReadOnlyDatabase db;
    late LibraryQueueStore store;
    const request = QueueLibraryDbQuery(sortMode: 'artist-asc');

    setUp(() {
      db = _ReadOnlyDatabase();
      store = LibraryQueueStore(db, historyFts: false, localFts: false);
    });

    test('sorts once, reads bounded batches and skips blank paths', () async {
      final ids = await store.playbackTracks(
        request,
        (row) => row['id'] as int,
      );
      expect(ids, [
        for (var i = 0; i < 1500; i++)
          if (i != 1) i,
      ]);
      expect(db.bufferSize, inInclusiveRange(1, 1499));
      expect(db.queries.single.split('ORDER BY'), hasLength(2));
      expect(db.queries.single, isNot(contains(' LIMIT ')));
      expect(db.cursor.closes, 1);
    });

    test(
      'a cancelled read releases the cursor and drops partial results',
      () async {
        var cancelled = true;
        Future<List<int>> read() => store.playbackTracks(request, (row) {
          final id = row['id'] as int;
          if (id == 520) cancelled = true;
          return id;
        }, isCancelled: () => cancelled);
        expect(await read(), isEmpty);
        expect(db.queries, isEmpty);
        cancelled = false;
        expect(await read(), isEmpty);
        expect(db.cursor.position, lessThan(522));
        expect(db.cursor.closes, 1);
      },
    );

    test('a failed decode also releases the cursor', () async {
      await expectLater(
        store.playbackTracks<int>(request, (_) => throw StateError('bad row')),
        throwsStateError,
      );
      expect(db.cursor.closes, 1);
    });
  });

  test(
    'queue SQL is pinned for every sort mode, filter and page shape',
    () async {
      final actual = <String, String>{};
      for (final sort in _sortModes) {
        actual['sort:$sort'] = await _digest((store) async {
          for (final cursor in [null, _cursor4, _cursor5]) {
            final request = QueueLibraryDbQuery(sortMode: sort, cursor: cursor);
            await store.trackPage(request);
            await store.albumPage(request);
          }
          final paged = QueueLibraryDbQuery(
            sortMode: sort,
            limit: 20,
            offset: 40,
          );
          await store.trackPage(paged);
          await store.albumPage(paged);
        });
      }
      for (final MapEntry(key: name, value: build) in _filters.entries) {
        actual['filter:$name'] = await _digest((store) async {
          for (final (sort, cursor) in [
            ('latest', null),
            ('latest', _cursor4),
            ('size-desc', null),
            ('size-desc', _cursor5),
            ('album-asc', _cursor4),
          ]) {
            final request = build(sort, cursor);
            await store.trackPage(request);
            await store.albumPage(request);
            await store.counts(request);
            await store.artistPage(request);
          }
        });
      }
      final mismatches = [
        for (final MapEntry(:key, :value) in actual.entries)
          if (_expectedDigests[key] != value) "    '$key': '$value',",
      ];
      expect(
        mismatches,
        isEmpty,
        reason: 'Changed SQL digests:\n${mismatches.join('\n')}',
      );
      expect(_expectedDigests.keys, unorderedEquals(actual.keys));
      // No snapshot query probes a row's path keys against History.
      expect(
        _snapshotSql.where((sql) => sql.contains('history_path_keys')),
        isEmpty,
      );
      expect(
        _snapshotSql.where((sql) => sql.contains('library_shadowed')),
        isNotEmpty,
      );
    },
  );
}
