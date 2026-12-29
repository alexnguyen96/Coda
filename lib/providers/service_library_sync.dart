import 'dart:io';

import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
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

  /// How many of the playlists have been read.
  final void Function(int done, int total)? onProgress;

  /// Marks a picture that came from the service, to tell it from one the
  /// person chose.
  static String coverName(String playlistId) => '${playlistId}_service';

  /// How long what a sync has read counts for one that takes it up again.
  static const _lasts = Duration(hours: 12);

  /// So many playlists that fail one after the other mean the service is in
  /// trouble itself.
  static const _patience = 10;

  /// What went wrong when the service failed at one thing only. Throws it
  /// where the rest would fail too, as without a connection, without
  /// a sign-in or at a busy service.
  static ServiceException _single(Object error) {
    final problem = error is ServiceException
        ? error
        : const ServiceException(ServiceProblem.unexpected);
    if (problem.problem != ServiceProblem.unexpected) throw problem;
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
    await collections.ensurePlaylistLoaded('');
    final known = {for (final row in before.playlists) row.id: row};
    final read = <String, ServicePlaylist>{};
    final failed = <ServicePlaylist>{};
    onProgress?.call(0, listed.length);
    set(library.copyWith(startedAt: since ?? now()));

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
      onProgress?.call(read.length - failed.length, listed.length);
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
      for (final playlist in playlists) {
        final trouble = await take(playlist);
        row = trouble == null ? 0 : row + 1;
        if (row == _patience) return trouble;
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
    ServiceException? fault;
    Future<T?> part<T>(Future<T> Function() read) async {
      try {
        return await read();
      } on Object catch (error) {
        fault ??= _single(error);
        return null;
      }
    }

    final albums = await part(client.albums);
    if (albums != null) set(library.copyWith(albums: albums));
    final artists = await part(client.artists);
    if (artists != null) set(library.copyWith(artists: artists));
    if (fault case final fault?) throw fault;
    set(library.copyWith(syncedAt: now()));
    return library;
  }

  Future<ServicePlaylist> _playlist(
    ServicePlaylist listed,
    ServicePlaylist? old,
    DateTime? since,
  ) async {
    final id = service.localPlaylistId(listed.id);
    var local = playlistById(id);
    if (old != null &&
        (old.link == PlaylistLink.removed ||
            old.link == PlaylistLink.followed && local == null)) {
      return listed.copyWith(link: PlaylistLink.removed);
    }
    final readAt = old?.readAt;
    if (old != null &&
        old.link != PlaylistLink.unread &&
        since != null &&
        readAt != null &&
        !readAt.isBefore(since)) {
      return old;
    }
    final revision = listed.revision;
    if (old != null &&
        old.link == PlaylistLink.followed &&
        revision != null &&
        revision == old.revision) {
      return _dress(
        listed.copyWith(keys: old.keys, readAt: now()),
        old,
        local!,
      );
    }
    final songs = await client.playlistTracks(listed);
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
        : p.basenameWithoutExtension(path) != coverName(local.id);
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
