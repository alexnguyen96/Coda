import 'dart:async';
import 'dart:io';

import 'package:mornye/services/motion_artwork_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/utils/file_access.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path_provider/path_provider.dart';

final _log = AppLogger('SongCanvases');

/// Finds the Canvas of songs, the short silent video an artist can give a
/// song at Spotify, and keeps the last ones on the device.
class SongCanvases {
  SongCanvases({
    required this.search,
    required this.mayLoad,
    Future<Directory> Function()? directory,
    MotionArtworkStore? store,
    this.keptBytes = 100 << 20,
  }) : _directory = directory ?? _defaultDirectory,
       _store = store ?? MotionArtworkStore(directory: _defaultDirectory);

  /// Where the video of a song is; null when it has none.
  final Future<Uri?> Function(WantedSong song) search;

  /// Whether a video may load over the connection there is now.
  final Future<bool> Function() mayLoad;

  /// How much space the videos may take.
  final int keptBytes;

  final Future<Directory> Function() _directory;
  final MotionArtworkStore _store;

  static const _keptAnswers = 300;
  final _known = <String, MotionArtwork?>{};

  static Future<Directory> _defaultDirectory() async =>
      Directory('${(await getTemporaryDirectory()).path}/song_canvases');

  String _key(WantedSong song) =>
      '${song.title}\n${song.artist}\n${song.source}';

  /// Whether the answer for [song] is there without a search.
  bool knows(WantedSong song) => _known.containsKey(_key(song));

  /// The answer [knows] speaks of.
  MotionArtwork? known(WantedSong song) => _known[_key(song)];

  /// The video of [song] on this device, or null. It never throws.
  Future<MotionArtwork?> find(WantedSong song) async {
    final key = _key(song);
    if (_known.containsKey(key)) return _known[key];
    // The songs of one title and artist share theirs, as they mostly do.
    final name = (album: song.title, artist: song.artist);
    try {
      var canvas = await _store.find(name);
      if (canvas == null) {
        if (!await mayLoad()) return null;
        final address = await search(song);
        if (address != null) {
          canvas = await _store.save(
            name,
            resolveSource: () async => '$address',
          );
          // It may load the next time.
          if (canvas == null) return null;
          unawaited(_makeRoom(canvas));
        }
      }
      _known[key] = canvas;
      if (_known.length > _keptAnswers) _known.remove(_known.keys.first);
      return canvas;
    } on ServiceException catch (error) {
      _log.d('No canvas now: ${error.problem.name}');
    } on Object catch (error) {
      _log.w('Could not look for a canvas: ${error.runtimeType}');
    }
    return null;
  }

  /// Deletes the oldest videos beyond [keptBytes], but not [last].
  Future<void> _makeRoom(MotionArtwork last) async {
    try {
      final files = <(File, FileStat)>[];
      await for (final entry in (await _directory()).list()) {
        if (entry is File && entry.path.endsWith('.mp4')) {
          files.add((entry, await entry.stat()));
        }
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var bytes = 0;
      for (final (file, stat) in files) {
        bytes += stat.size;
        final source = file.absolute.uri.toString();
        if (bytes <= keptBytes || source == last.source) continue;
        await deleteFileQuietly(file);
        _known.removeWhere((_, canvas) => canvas?.source == source);
      }
    } on FileSystemException {
      // The system may have cleared the folder meanwhile.
    }
  }
}
