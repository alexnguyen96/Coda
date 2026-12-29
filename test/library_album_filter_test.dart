import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;
import 'package:mornye/services/history_database.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/library_queue_store.dart';
import 'package:mornye/providers/library_song_reads.dart';
import 'package:mornye/services/library_schema.dart';
import 'package:mornye/services/library_row_mapper.dart';
import 'package:mornye/services/sqlite_helpers.dart' as sqlite;

const _artists = ['Aurora Lane', 'Night Shift', 'Paper Moons'];
const _formats = ['flac', 'm4a', 'mp3'];

Future<void> _addScanned(
  Database db,
  String id,
  String path, {
  required String album,
  required String artist,
  required int number,
  required String source,
  required int day,
}) async {
  final json = LocalLibraryItem(
    id: id,
    sourceId: source,
    trackName: number.isEven ? 'Night Song $number' : 'Day Song $number',
    artistName: artist,
    albumName: album,
    albumArtist: artist,
    filePath: path,
    coverPath: number == 2 ? '/Users/me/Covers/$day.jpg' : null,
    scannedAt: DateTime.utc(2026, 9, day, number),
    fileModTime: day * 100 + number,
    isrc: number == 3 ? 'BAD' : 'USAAA26${'$day$number'.padLeft(5, '0')}',
    trackNumber: number,
    totalTracks: day % 3 == 0 ? null : 4,
    discNumber: 1,
    totalDiscs: 1,
    bitDepth: switch ((day + number) % 3) {
      0 => 24,
      1 => 16,
      _ => null,
    },
    genre: day.isEven || number == 1 ? 'Pop' : null,
    label: day % 3 == 1 ? null : 'Label',
    releaseDate: '${2000 + day}',
    format: _formats[(day + number) % 3],
  ).toJson();
  await db.insert('library', LibraryRowMapper.encode(json));
  final batch = db.batch();
  sqlite.putPathKeysInBatch(batch, 'library_path_keys', id, path);
  await batch.commit(noResult: true);
}

Map<String, dynamic> _download(
  String id,
  String path, {
  required String album,
  required String artist,
  required int number,
  required int day,
}) => {
  'id': id,
  'trackName': number.isEven ? 'Night Track $number' : 'Track $number',
  'artistName': artist,
  'albumName': album,
  'albumArtist': day % 4 == 0 ? null : artist,
  'coverUrl': 'https://covers.example/$day.jpg',
  'filePath': path,
  'service': 'example-provider',
  'downloadedAt': DateTime.utc(2026, 8, day, number).toIso8601String(),
  'isrc': number == 2 ? 'DL$day' : 'USBBB26${'$day$number'.padLeft(5, '0')}',
  'trackNumber': number,
  'totalTracks': 3,
  'discNumber': 1,
  'totalDiscs': 1,
  'quality': switch (number) {
    1 => '24-bit/96kHz',
    2 => '16-bit/44.1kHz',
    _ => '320 kbps',
  },
  'bitDepth': switch (number) {
    1 => 24,
    2 => 16,
    _ => null,
  },
  'genre': day.isOdd || number == 1 ? 'Rock' : null,
  'label': day.isEven ? 'Label' : null,
  'releaseDate': '${2010 + day}',
  'format': _formats[(day + number + 1) % 3],
};

/// Albums of one to four songs by three album artists in every source
/// state; some scanned songs are also downloads, which hides them.
Future<void> _seed() async {
  final library = await LibraryDatabase.instance.database;
  for (final (id, available, enabled) in [
    ('music', 1, 1),
    ('offline', 0, 1),
    ('disabled', 1, 0),
  ]) {
    await library.insert('library_sources', {
      'id': id,
      'path': '/Volumes/$id',
      'display_name': id,
      'available': available,
      'enabled': enabled,
    });
  }
  const sources = ['legacy', 'music', 'music', 'offline', 'disabled'];
  final downloads = <Map<String, dynamic>>[];
  for (var day = 1; day <= 18; day++) {
    final artist = _artists[day % 3];
    final album = 'Album $day';
    for (var number = 1; number <= day % 4 + 1; number++) {
      final path =
          '/Users/me/Music/A$day/$number.${_formats[(day + number) % 3]}';
      await _addScanned(
        library,
        'l-$day-$number',
        path,
        album: album,
        artist: artist,
        number: number,
        source: sources[(day + number) % sources.length],
        day: day,
      );
      if (day % 5 == 0 && number == 1) {
        downloads.add(
          _download(
            'h-shadow-$day',
            path,
            album: album,
            artist: artist,
            number: number,
            day: day,
          ),
        );
      }
    }
  }
  for (var day = 1; day <= 12; day++) {
    for (var number = 1; number <= day % 3 + 1; number++) {
      downloads.add(
        _download(
          'h-$day-$number',
          '/Users/me/Downloads/D$day/$number.${_formats[(day + number + 1) % 3]}',
          album: 'Download $day',
          artist: _artists[(day + 1) % 3],
          number: number,
          day: day,
        ),
      );
    }
  }
  await HistoryDatabase.instance.upsertBatch(downloads);
}

final _filters = <String, QueueLibraryDbQuery Function(String, bool)>{
  'unfiltered': (sort, singles) =>
      QueueLibraryDbQuery(sortMode: sort, includeSingleTrackAlbums: singles),
  for (final artist in [..._artists, ' NIGHT Shift '])
    'artist $artist': (sort, singles) => QueueLibraryDbQuery(
      sortMode: sort,
      includeSingleTrackAlbums: singles,
      albumArtist: artist,
    ),
  'search night': (sort, singles) => QueueLibraryDbQuery(
    sortMode: sort,
    includeSingleTrackAlbums: singles,
    searchQuery: 'night',
  ),
  'search moons': (sort, singles) => QueueLibraryDbQuery(
    sortMode: sort,
    includeSingleTrackAlbums: singles,
    searchQuery: 'paper moons',
  ),
  for (final quality in ['hires', 'cd', 'lossy'])
    'quality $quality': (sort, singles) => QueueLibraryDbQuery(
      sortMode: sort,
      includeSingleTrackAlbums: singles,
      quality: quality,
    ),
  for (final format in ['flac', 'm4a'])
    'format $format': (sort, singles) => QueueLibraryDbQuery(
      sortMode: sort,
      includeSingleTrackAlbums: singles,
      format: format,
    ),
  for (final metadata in [
    'missing-genre',
    'complete',
    'incorrect-isrc-format',
    'incomplete-album',
    'unknown-album-completeness',
  ])
    'metadata $metadata': (sort, singles) => QueueLibraryDbQuery(
      sortMode: sort,
      includeSingleTrackAlbums: singles,
      metadata: metadata,
    ),
  'artist and search': (sort, singles) => QueueLibraryDbQuery(
    sortMode: sort,
    includeSingleTrackAlbums: singles,
    albumArtist: 'Night Shift',
    searchQuery: 'song',
  ),
  'artist and completeness': (sort, singles) => QueueLibraryDbQuery(
    sortMode: sort,
    includeSingleTrackAlbums: singles,
    albumArtist: 'Aurora Lane',
    metadata: 'incomplete-album',
  ),
};

QueueLibraryDbQuery _scoped(
  QueueLibraryDbQuery request, {
  String? source,
  bool includeLocal = true,
  int limit = 4,
  int offset = 0,
  QueueLibraryDbCursor? cursor,
}) => QueueLibraryDbQuery(
  includeSingleTrackAlbums: request.includeSingleTrackAlbums,
  albumArtist: request.albumArtist,
  searchQuery: request.searchQuery,
  quality: request.quality,
  format: request.format,
  metadata: request.metadata,
  sortMode: request.sortMode,
  source: source,
  includeLocal: includeLocal,
  limit: limit,
  offset: offset,
  cursor: cursor,
);

/// Every album page of [request]: cursor pages of four, then one offset
/// page.
Future<List<Object?>> _pages(
  LibraryQueueStore store,
  QueueLibraryDbQuery request,
) async {
  final pages = <Object?>[];
  QueueLibraryDbCursor? cursor;
  for (var page = 0; page < 20; page++) {
    final result = await store.albumPage(
      _scoped(
        request,
        source: request.source,
        includeLocal: request.includeLocal,
        cursor: cursor,
      ),
    );
    pages.add(result.rows);
    cursor = result.nextCursor;
    if (result.rows.length < 4 || cursor == null) break;
  }
  pages.add(
    (await store.albumPage(
      _scoped(
        request,
        source: request.source,
        includeLocal: request.includeLocal,
        offset: 4,
      ),
    )).rows,
  );
  return pages;
}

/// SHA-256 of every album page per filter, captured from the album page SQL
/// of 0331d5ec, which aggregated every album for a filtered page.
const _expectedDigests = <String, String>{
  'unfiltered':
      'd093f6a17090ae6a7eb522b784797800ff63e501000222c89c179ecac3ec56c5',
  'artist Aurora Lane':
      '5de167330f16206828951a4c17133a4205cf8860220580ff3489d53e7822457a',
  'artist Night Shift':
      '8af00ee5b6fe0ee9e9f13cce734ce88278120679e59f2afb0e06d012b79f780a',
  'artist Paper Moons':
      '301c59262fe1c7907776046c82bca39e023b9ee58f58139776653daa078bd7fb',
  'artist  NIGHT Shift ':
      '8af00ee5b6fe0ee9e9f13cce734ce88278120679e59f2afb0e06d012b79f780a',
  'search night':
      '36ff9d3702fa11157f0f95eb02c11db33683da2627c4c95d4aea86f6feb2e20a',
  'search moons':
      '301c59262fe1c7907776046c82bca39e023b9ee58f58139776653daa078bd7fb',
  'quality hires':
      '29cacb6284169bb82273475d86a366be8d6eea1012a646d6c66485433e898f61',
  'quality cd':
      '166f8a5044b9d00be1550914a4742178949a46105aebbb9dffe132313b0263cb',
  'quality lossy':
      '509538302f38fef2268e8050462e1e0896a689b94f4c390e5442195aa9ceba09',
  'format flac':
      '17455b4f508a4c891475991b589becf0390f68be73a521894fd30069e9caebbd',
  'format m4a':
      '7b09dd356a36044d47d1f0a6480ab3fd50f060b099896a7462cef250157904c5',
  'metadata missing-genre':
      '483f3069fff946eb2f1f322a4005d4f8e2dc80e36dbaecee2c73667af7e042a0',
  'metadata complete':
      'c2c4836e671d6826587854e82084b52db4d3af2d1b64ed5cdaf006133acd071e',
  'metadata incorrect-isrc-format':
      'c23d0e3f993aa4376a6a5ec8ac6e4a06b08d7a0bfd778608a6efc1eb4961f4c6',
  'metadata incomplete-album':
      'dc54ef6dc29a61fea392b4c94183367f7d7e8f5f0dc6c7e8a2d5c22101e12042',
  'metadata unknown-album-completeness':
      '3c6ed96d89cdacfcdf66478ed4b34a59c23229e8e80d18622d55e97af146dcd1',
  'artist and search':
      '820ab9f1a2cd7c2f931afb041bfc18ceaffc1088e5b14ce921cb0186c2c7f564',
  'artist and completeness':
      '4f4ecba1fefde02dcab8cb084ff435e97476a9e220888406970d3bebad0731a2',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('library-album-filter-');
    sqfliteFfiInit();
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactoryFfi;
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      await LibraryDatabase.instance.close();
      await HistoryDatabase.instance.close();
      messenger.setMockMethodCallHandler(paths, null);
      databaseFactory = previousFactory;
      await root.delete(recursive: true);
    });
  });

  test(
    'album split across history and a scan opens all ten tracks in order',
    () async {
      const album = '22, A Million';
      const artist = 'Bon Iver';
      final db = await LibraryDatabase.instance.database;
      for (final number in [3, 9]) {
        await _addScanned(
          db,
          's$number',
          '/music/$number.flac',
          album: album,
          artist: artist,
          number: number,
          source: 'legacy',
          day: 2,
        );
        await db.update(
          'library',
          {
            'track_name': number == 3 ? '33 "GOD"' : '____45_____',
            'album_artist': ' ',
            'album_key': '22, a million|',
          },
          where: 'id = ?',
          whereArgs: ['s$number'],
        );
      }
      await LibrarySchema.upgrade(db, 25, LibrarySchema.version);
      await HistoryDatabase.instance.upsertBatch([
        for (final number in [1, 2, 4, 5, 6, 7, 8, 10])
          _download(
            'd$number',
            '/music/$number.flac',
            album: album,
            artist: artist,
            number: number,
            day: 2,
          ),
        _download(
          'deluxe',
          '/music/deluxe.flac',
          album: '$album (Deluxe)',
          artist: artist,
          number: 1,
          day: 2,
        ),
        _download(
          'other',
          '/music/other.flac',
          album: album,
          artist: 'Another artist',
          number: 1,
          day: 2,
        ),
      ]);
      const query = QueueLibraryDbQuery(
        combineAlbumSources: true,
        sortMode: 'a-z',
      );
      final library = LibraryDatabase.instance;
      final counts = await library.getQueueCounts(query);
      expect(
        [counts.albumCount, counts.singleTrackCount, counts.allTrackCount],
        [1, 2, 12],
      );
      final albumRow = (await library.getQueueAlbumPage(query)).single;
      expect(albumRow['queue_source'], 'mixed');
      expect(albumRow['track_count'], 10);
      final key = albumRow['album_key'] as String;
      final songs = await readLibrarySongs(includeLocal: true, albumKey: key);
      expect(songs.map((song) => song.filePath), [
        for (var n = 1; n <= 10; n++) '/music/$n.flac',
      ]);
      final search = (await library.getQueueAlbumPage(
        const QueueLibraryDbQuery(
          combineAlbumSources: true,
          searchQuery: 'Night Track',
        ),
      )).single;
      expect(search['queue_source'], 'mixed');
      final singles = await library.getQueueTrackPage(
        const QueueLibraryDbQuery(
          combineAlbumSources: true,
          filterMode: 'singles',
        ),
      );
      expect(singles.length, 2);
      final onlyDownloads = await library.getQueueAlbumPage(
        const QueueLibraryDbQuery(
          combineAlbumSources: true,
          source: 'downloaded',
        ),
      );
      expect(onlyDownloads.single['track_count'], 8);
      final keys = <String>[];
      QueueLibraryDbCursor? cursor;
      do {
        final page = await library.getQueueAlbumPageResult(
          QueueLibraryDbQuery(
            combineAlbumSources: true,
            includeSingleTrackAlbums: true,
            sortMode: 'a-z',
            limit: 1,
            cursor: cursor,
          ),
        );
        keys.addAll(page.rows.map((row) => row['album_key'] as String));
        cursor = page.rows.isEmpty ? null : page.nextCursor;
      } while (cursor != null && keys.length <= 3);
      expect(keys.toSet().length, 3);
      expect(keys.length, 3);
    },
  );

  test(
    'filtered album pages keep their rows, counts, sort keys and order',
    () async {
      await _seed();
      final db = await LibraryDatabase.instance.database;
      // Creates the size tables the size sort joins and attaches History.
      await LibraryDatabase.instance.getQueueAlbumPageResult(
        const QueueLibraryDbQuery(sortMode: 'size-desc'),
      );
      final snapshot = sqlite.LibraryShadowSnapshot();
      final actual = <String, String>{};
      for (final MapEntry(key: name, value: build) in _filters.entries) {
        final results = <Object?>[];
        for (final fts in [false, true]) {
          LibraryQueueStore store({bool shadow = false}) => LibraryQueueStore(
            db,
            historyFts: fts && HistoryDatabase.instance.searchFtsAvailable,
            localFts: fts && LibraryDatabase.instance.searchFtsAvailable,
            shadowSnapshot: shadow,
          );
          for (final sort in [
            'latest',
            'album-asc',
            'artist-desc',
            'release-newest',
            'size-desc',
          ]) {
            for (final singles in [false, true]) {
              for (final (source, includeLocal) in [
                (null, true),
                ('downloaded', true),
                ('local', true),
                (null, false),
              ]) {
                final request = _scoped(
                  build(sort, singles),
                  source: source,
                  includeLocal: includeLocal,
                );
                final rowCheck = await _pages(store(), request);
                final viaSnapshot = await snapshot.read(
                  db,
                  (shadow) => _pages(store(shadow: shadow), request),
                );
                expect(
                  viaSnapshot,
                  rowCheck,
                  reason: '$name $sort $singles $source $includeLocal',
                );
                results.add(rowCheck);
              }
            }
          }
        }
        actual[name] = sha256
            .convert(utf8.encode(jsonEncode(results)))
            .toString();
      }
      final mismatches = [
        for (final MapEntry(:key, :value) in actual.entries)
          if (_expectedDigests[key] != value) "  '$key': '$value',",
      ];
      expect(
        mismatches,
        isEmpty,
        reason: 'Changed album pages:\n${mismatches.join('\n')}',
      );
      expect(_expectedDigests.keys, unorderedEquals(actual.keys));
    },
  );
}
