import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:path/path.dart' as p;

/// Draws a cover with a name on it, in the color of the picture at an
/// address. Gives a file of its own, or null when it cannot now.
typedef DrawPlaylistCover = Future<File?> Function(String name, String? art);

/// Covers for the Library's playlists that follow one of a service which has
/// no picture there: the name on the color of the first song's cover.
abstract final class ServicePlaylistCovers {
  /// Stands for such a cover where a playlist keeps the address of its
  /// picture, to tell a cover the person took off from one never drawn.
  static const mark = 'drawn';

  static const _drawn = '_drawn_';

  /// The file's name says what is on it, so that a new name or another first
  /// song shows.
  static String _fileName(UserPlaylistCollection playlist) {
    final about = '${playlist.name}\n${playlist.firstSongCover ?? ''}';
    final sum = '${sha1.convert(utf8.encode(about))}'.substring(0, 12);
    return '${playlist.id}$_drawn$sum';
  }

  /// Whether the picture at [path] was drawn here and not chosen.
  static bool isDrawn(String path) =>
      p.basenameWithoutExtension(path).contains(_drawn);

  /// What [row] needs: a cover of the name [fileName] unless that is null,
  /// and its [mark] unless it has it. Null when it is fine as it is.
  static ({String? fileName})? need(
    ServicePlaylist row,
    UserPlaylistCollection? playlist,
  ) {
    if (row.cover != null ||
        row.link != PlaylistLink.followed ||
        playlist == null) {
      return null;
    }
    final path = playlist.coverImagePath;
    if (path == null || path.isEmpty) {
      // Taken off by the person.
      if (row.shownCover != null) return null;
      return (fileName: _fileName(playlist));
    }
    if (!isDrawn(path)) return null;
    final fileName = _fileName(playlist);
    if (p.basenameWithoutExtension(path) != fileName) {
      return (fileName: fileName);
    }
    return row.shownCover == null ? (fileName: null) : null;
  }
}
