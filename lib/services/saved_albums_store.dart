import 'dart:convert';

import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_collections_database.dart';
import 'package:sqflite/sqflite.dart';

/// The albums found online that are in the Library, in a table of their own
/// beside the playlists. It stays on this device, and in its backups.
class SavedAlbumsStore {
  SavedAlbumsStore({Future<Database> Function()? open})
    : _open = open ?? (() => LibraryCollectionsDatabase.instance.database);

  /// The albums' entry among a backup's choices.
  static const backupKey = 'saved_albums';

  static const _table = 'saved_albums';

  final Future<Database> Function() _open;

  Future<Database> _database() async {
    final db = await _open();
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_table (
        album_key TEXT PRIMARY KEY,
        album_json TEXT NOT NULL,
        tracks_json TEXT NOT NULL,
        added_at TEXT NOT NULL
      )
    ''');
    return db;
  }

  /// Every album without its songs, the newest first.
  Future<List<SavedAlbum>> albums() async {
    final db = await _database();
    final rows = await db.query(
      _table,
      columns: ['album_json'],
      orderBy: 'added_at DESC, rowid DESC',
    );
    return [
      for (final row in rows)
        ?SavedAlbum.fromJson(_decode(row['album_json'] as String)),
    ];
  }

  Future<List<Track>> tracks(String key) async {
    final db = await _database();
    final rows = await db.query(
      _table,
      columns: ['tracks_json'],
      where: 'album_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty
        ? const []
        : _tracks(_decode(rows.first['tracks_json'] as String));
  }

  Future<void> save(SavedAlbum album, List<Track> tracks) async =>
      _put(await _database(), album, tracks);

  Future<void> remove(String key) async {
    final db = await _database();
    await db.delete(_table, where: 'album_key = ?', whereArgs: [key]);
  }

  /// Every album with its songs for the app's backup, or null when there are
  /// none.
  Future<String?> exportJson() async {
    final db = await _database();
    final rows = await db.query(_table, orderBy: 'added_at, rowid');
    final albums = [
      for (final row in rows)
        if (_decode(row['album_json'] as String)
            case final Map<String, dynamic> album)
          {...album, 'tracks': _decode(row['tracks_json'] as String)},
    ];
    return albums.isEmpty ? null : jsonEncode(albums);
  }

  /// Adds the albums of a backup made by [exportJson] to those that are here.
  Future<void> restoreFromBackup(String saved) async {
    final albums = _decode(saved);
    if (albums is! List) return;
    final db = await _database();
    await db.transaction((txn) async {
      for (final json in albums) {
        final album = SavedAlbum.fromJson(json);
        if (album == null) continue;
        final tracks = _tracks((json as Map)['tracks']);
        if (tracks.isNotEmpty) await _put(txn, album, tracks);
      }
    });
  }

  static Future<void> _put(
    DatabaseExecutor db,
    SavedAlbum album,
    List<Track> tracks,
  ) => db.insert(_table, {
    'album_key': album.key,
    'album_json': jsonEncode(album.toJson()),
    'tracks_json': jsonEncode([for (final track in tracks) track.toJson()]),
    'added_at': album.added.toIso8601String(),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  static Object? _decode(String json) {
    try {
      return jsonDecode(json);
    } on FormatException {
      return null;
    }
  }

  static List<Track> _tracks(Object? json) => [
    if (json is List)
      for (final track in json)
        if (track is Map<String, dynamic>) Track.fromJson(track),
  ];
}
