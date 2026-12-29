import 'dart:async';
import 'dart:io';

import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_covers.dart';
import 'package:mornye/services/service_library/playlist_mirror.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;

final _log = AppLogger('ServiceLibrarySync');

/// Reads a person's library at a service and keeps a playlist of the
/// Library's for each of theirs. What the person changed here stays: songs
/// they added, took out or moved, a name or a picture they gave, and a
/// playlist they deleted.
///
/// The lists of albums and artists come first, as they take a few requests
/// only. The songs follow, first of every playlist, then of the albums, which
/// can take minutes.
///
/// A playlist the service fails at does not stop the others: it is asked for
/// once more at the end and then stands as [PlaylistLink.unread]. A sync that
/// broke off is taken up again where it stopped.
class ServiceLibrarySync {
  ServiceLibrarySync({
    required this.service,
    required this.client,
    required this.collections,
    required this.playlistById,
    required this.fetchPicture,
    required this.now,
    this.onProgress,
  });

  final LibraryService service;
  final ServiceClient client;
  final LibraryCollectionsNotifier collections;
  final UserPlaylistCollection? Function(String id) playlistById;

  /// Saves the picture at an address to a file, or gives null.
  final Future<File?> Function(String url) fetchPicture;
  final DateTime Function() now;

  /// How far [step] is. The total is 0 where the service does not tell it.
  final void Function(ServiceStep step, int done, int total)? onProgress;

  /// Marks a picture that came from the service, to tell it from one the
  /// person chose.
  static String coverName(String playlistId) => '${playlistId}_service';

  /// How long what a sync has read counts for one that takes it up again.
  static const _lasts = Duration(hours: 12);

  /// So many playlists that fail one after the other mean the service is in
  /// trouble itself.
  static const _patience = 10;

  /// How much more than another failure one without an answer counts, as each
  /// takes minutes.
  static const _slowness = 4;

  /// How many albums are asked for their songs at once.
  static const _albumsAtOnce = 25;

  /// How long the songs of an album count that has as many as before.
  static const _albumLasts = Duration(days: 7);

  /// The songs of playlists that were asked for before their turn.
  final _ahead = <String, Future<List<Track>?>>{};

  /// What went wrong when the service failed at one thing only. Throws it
  /// where the rest would fail too, as without a connection, without
  /// a sign-in or at a busy service.
  static ServiceException _single(Object error) {
    final problem = error is ServiceException
        ? error
        : const ServiceException(ServiceProblem.unexpected);
    if (!problem.problem.passing) throw problem;
    _log.w(
      'Passed over a part: '
      '${error is ServiceException ? error : error.runtimeType}',
    );
    return problem;
  }

  /// Hands every step that is worth keeping to [keep], so that one that
  /// fails later loses nothing. With [again] it reads only what the last one
  /// did not.
  Future<ServiceLibrary> run(
    ServiceLibrary before,
    void Function(ServiceLibrary library) keep, {
    bool again = false,
  }) async {
    var library = before;
    void set(ServiceLibrary next) => keep(library = next);

    final last = before.startedAt;
    final brokeOff = last != null && (before.syncedAt?.isBefore(last) ?? true);
    final since =
        last != null &&
            (again || brokeOff) &&
            now().difference(last).abs() < _lasts
        ? last
        : null;
    final listed = await client.playlists();
    // Until the Library is here, every playlist would look deleted.
    if (!await collections.ensureReadable()) {
      throw StateError('The Library could not be read');
    }
    final known = {for (final row in before.playlists) row.id: row};
    final read = <String, ServicePlaylist>{};
    final failed = <ServicePlaylist>{};
    final begun = since ?? now();
    onProgress?.call(ServiceStep.playlists, 0, listed.length);
    set(library.copyWith(startedAt: begun));

    ServiceException? fault;

    /// Hands the rows that have come so far to [put] with every part, and at
    /// the end says that they are all. What comes twice counts once.
    Future<void> gather<T>(
      ServiceStep step,
      Stream<ServicePart<T>> parts,
      String Function(T row) idOf,
      void Function(Map<String, T> rows, {required bool all}) put,
    ) async {
      final rows = <String, T>{};
      final reader = StreamIterator(parts);
      try {
        while (true) {
          final bool more;
          try {
            more = await reader.moveNext();
          } on Object catch (error) {
            fault ??= _single(error);
            return;
          }
          if (!more) return put(rows, all: true);
          final part = reader.current;
          rows.addAll({for (final row in part.rows) idOf(row): row});
          onProgress?.call(step, rows.length, part.total ?? 0);
          put(rows, all: false);
        }
      } finally {
        unawaited(reader.cancel());
      }
    }

    final albums = {for (final album in before.albums) album.id: album};
    await gather(ServiceStep.albums, client.albums(), (album) => album.id, (
      rows, {
      required all,
    }) {
      set(
        library.copyWith(
          albums: [
            for (final album in rows.values)
              if (album.tracks.isNotEmpty)
                album.copyWith(readAt: begun)
              else
                album.copyWith(
                  tracks: albums[album.id]?.tracks,
                  readAt: albums[album.id]?.readAt,
                ),
            if (!all)
              for (final album in before.albums)
                if (!rows.containsKey(album.id)) album,
          ],
        ),
      );
    });
    final artists = {for (final artist in before.artists) artist.id: artist};
    await gather(ServiceStep.artists, client.artists(), (artist) => artist.id, (
      rows, {
      required all,
    }) {
      set(
        library.copyWith(
          artists: [
            for (final artist in rows.values)
              // The picture is the first thing a service in trouble leaves out.
              artist.picture == null && artists[artist.id]?.picture != null
                  ? artists[artist.id]!
                  : artist,
            if (!all)
              for (final artist in before.artists)
                if (!rows.containsKey(artist.id)) artist,
          ],
        ),
      );
    });
    onProgress?.call(ServiceStep.playlists, 0, listed.length);

    /// Tells what the service said when it failed at [playlist] alone.
    Future<ServiceException?> take(ServicePlaylist playlist) async {
      final old = known[playlist.id];
      ServiceException? trouble;
      try {
        read[playlist.id] = await _playlist(playlist, old, since);
        failed.remove(playlist);
      } on Object catch (error) {
        trouble = _single(error);
        failed.add(playlist);
        // One that was read before stays as it was.
        read[playlist.id] = old != null && old.link != PlaylistLink.unread
            ? old
            : playlist.copyWith(
                link: PlaylistLink.unread,
                keys: old?.keys,
                shownCover: () => old?.shownCover,
              );
      }
      onProgress?.call(
        ServiceStep.playlists,
        read.length - failed.length,
        listed.length,
      );
      set(
        library.copyWith(
          playlists: [
            for (final row in listed) ?read[row.id] ?? known[row.id],
            for (final row in before.playlists)
              if (!listed.any((other) => other.id == row.id)) row,
          ],
        ),
      );
      return trouble;
    }

    /// Stops at too many failures in a row, and tells of the last one then.
    Future<ServiceException?> takeAll(List<ServicePlaylist> playlists) async {
      var row = 0;
      for (final (index, playlist) in playlists.indexed) {
        for (final next in playlists.skip(index).take(client.sideBySide)) {
          if (!_ahead.containsKey(next.id) &&
              _needsSongs(next, known[next.id], since)) {
            _ahead[next.id] = client.playlistTracks(next)..ignore();
          }
        }
        final trouble = await take(playlist);
        row = switch (trouble?.problem) {
          null => 0,
          ServiceProblem.slow => row + _slowness,
          _ => row + 1,
        };
        if (row >= _patience) return trouble;
      }
      return null;
    }

    bool failedBefore(ServicePlaylist playlist) =>
        known[playlist.id]?.link == PlaylistLink.unread;
    // The Library puts a new playlist first, so the last one is made first.
    final order = listed.reversed.toList();
    final trouble = await takeAll([
      for (final playlist in order)
        if (!failedBefore(playlist)) playlist,
    ]);
    if (trouble != null) throw trouble;
    // The others are safe now, so these may fail.
    await takeAll([
      for (final playlist in order)
        if (failedBefore(playlist) || failed.contains(playlist)) playlist,
    ]);
    // An empty answer after a full one is more likely a fault than a choice.
    if (listed.isNotEmpty) {
      final gone = [
        for (final row in before.playlists)
          if (!read.containsKey(row.id)) row,
      ];
      await _deleteGone(gone);
      set(
        library.copyWith(
          playlists: [for (final row in listed) ?read[row.id] ?? known[row.id]],
        ),
      );
    }

    final wanted = [
      for (final album in library.albums)
        if (!_hasSongs(album, begun)) album,
    ];
    for (var start = 0; start < wanted.length; start += _albumsAtOnce) {
      onProgress?.call(ServiceStep.albumSongs, start, wanted.length);
      final some = wanted.skip(start).take(_albumsAtOnce).toList();
      final List<ServiceAlbum> found;
      try {
        found = await client.withSongs(some);
      } on Object catch (error) {
        // Each has its songs read when it is opened.
        fault ??= _single(error);
        break;
      }
      final songs = {for (final album in found) album.id: album.tracks};
      final at = now();
      set(
        library.copyWith(
          albums: [
            for (final album in library.albums)
              songs.containsKey(album.id)
                  ? album.copyWith(tracks: songs[album.id], readAt: at)
                  : album,
          ],
        ),
      );
    }
    if (fault case final fault?) throw fault;
    set(library.copyWith(syncedAt: now()));
    return library;
  }

  static bool _hasSongs(ServiceAlbum album, DateTime begun) {
    final readAt = album.readAt;
    if (readAt == null) return false;
    return !readAt.isBefore(begun) ||
        album.count > 0 &&
            album.count == album.tracks.length &&
            begun.difference(readAt) < _albumLasts;
  }

  /// Whether the person deleted the playlist here that follows [old].
  bool _isRemoved(ServicePlaylist old) =>
      old.link == PlaylistLink.removed ||
      old.link == PlaylistLink.followed &&
          playlistById(service.localPlaylistId(old.id)) == null;

  /// Whether the sync that is taken up again has read [old] already.
  static bool _isRead(ServicePlaylist old, DateTime? since) {
    final readAt = old.readAt;
    return old.link != PlaylistLink.unread &&
        since != null &&
        readAt != null &&
        !readAt.isBefore(since);
  }

  static bool _isSame(ServicePlaylist listed, ServicePlaylist old) =>
      old.link == PlaylistLink.followed &&
      listed.revision != null &&
      listed.revision == old.revision;

  bool _needsSongs(
    ServicePlaylist listed,
    ServicePlaylist? old,
    DateTime? since,
  ) =>
      old == null ||
      !_isRemoved(old) && !_isRead(old, since) && !_isSame(listed, old);

  Future<ServicePlaylist> _playlist(
    ServicePlaylist listed,
    ServicePlaylist? old,
    DateTime? since,
  ) async {
    final id = service.localPlaylistId(listed.id);
    var local = playlistById(id);
    if (old != null && _isRemoved(old)) {
      return listed.copyWith(link: PlaylistLink.removed);
    }
    if (old != null && _isRead(old, since)) return old;
    if (old != null && _isSame(listed, old)) {
      return _dress(
        listed.copyWith(keys: old.keys, readAt: now()),
        old,
        local!,
      );
    }
    final songs =
        await (_ahead.remove(listed.id) ?? client.playlistTracks(listed));
    if (songs == null) {
      return local == null
          ? listed.copyWith(link: PlaylistLink.withheld, readAt: now())
          : listed.copyWith(
              keys: old?.keys,
              shownCover: () => old?.shownCover,
              readAt: now(),
            );
    }
    if (local == null) {
      final name = listed.name.trim();
      await collections.createPlaylistAs(
        id,
        name.isEmpty ? service.label : name,
      );
    }
    final keys = playlistImportKeys(songs).toList();
    await _mirror(id, old?.keys ?? const [], keys, songs);
    local = playlistById(id);
    final next = listed.copyWith(keys: keys, readAt: now());
    return local == null ? next : _dress(next, old, local);
  }

  Future<void> _mirror(
    String id,
    List<String> before,
    List<String> incoming,
    List<Track> songs,
  ) async {
    await collections.ensurePlaylistLoaded(id);
    final local = playlistById(id);
    if (local == null) return;
    final plan = PlaylistMirror(
      before: before,
      incoming: incoming,
      current: [for (final entry in local.tracks) entry.key],
    );
    if (plan.remove.isNotEmpty) {
      await collections.takeTracksOutOfPlaylist(id, plan.remove);
    }
    if (plan.adds) {
      // All of them, as a song's place among its repeats names it.
      await collections.addMirroredTracks(id, songs);
      if (plan.unwanted.isNotEmpty) {
        await collections.takeTracksOutOfPlaylist(id, plan.unwanted);
      }
    }
    final order = plan.order({...?playlistById(id)?.trackKeys});
    if (order != null && order.isNotEmpty) {
      await collections.reorderPlaylistTracks(id, order);
    }
  }

  /// Brings the name and the picture over where the person left them alone.
  Future<ServicePlaylist> _dress(
    ServicePlaylist playlist,
    ServicePlaylist? old,
    UserPlaylistCollection local,
  ) async {
    if (old != null && old.name != playlist.name && local.name == old.name) {
      await collections.renamePlaylist(local.id, playlist.name);
    }
    final url = playlist.cover, shown = old?.shownCover;
    final path = local.coverImagePath;
    final chosen = path == null
        // Taken off by the person.
        ? shown != null
        : p.basenameWithoutExtension(path) != coverName(local.id) &&
              !ServicePlaylistCovers.isDrawn(path);
    if (url == null || chosen || (shown != null && _same(url, shown))) {
      return playlist.copyWith(shownCover: () => shown);
    }
    File? file;
    try {
      file = await fetchPicture(url);
      if (file == null) return playlist.copyWith(shownCover: () => shown);
      await collections.setPlaylistCover(
        local.id,
        file.path,
        fileName: coverName(local.id),
      );
      return playlist.copyWith(shownCover: () => url);
    } on Object {
      // The playlist shows the covers of its songs instead.
      return playlist.copyWith(shownCover: () => shown);
    } finally {
      try {
        await file?.delete();
      } on FileSystemException {
        // The system clears its folder for such files.
      }
    }
  }

  /// Apple signs the addresses of pictures anew each time, after the "?".
  static bool _same(String a, String b) =>
      a.split('?').first == b.split('?').first;

  Future<void> _deleteGone(List<ServicePlaylist> gone) async {
    final ids = untouched(service, gone, playlistById);
    if (ids.isNotEmpty) await collections.deletePlaylists(ids);
  }

  /// The Library's playlists for [rows] that hold nothing but what came from
  /// the service. One with a song of the person's own is theirs to delete.
  static List<String> untouched(
    LibraryService service,
    Iterable<ServicePlaylist> rows,
    UserPlaylistCollection? Function(String id) playlistById,
  ) => [
    for (final row in rows)
      if (row.link == PlaylistLink.followed)
        if (playlistById(service.localPlaylistId(row.id)) case final local?
            when row.keys.toSet().containsAll(local.trackKeys))
          local.id,
  ];
}
