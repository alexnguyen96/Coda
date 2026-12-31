import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';

export 'package:mornye/services/service_library/service_editor.dart'
    show SongPlace, SongRating;

/// The services the person is signed in at, the one they would see a thing
/// of first at the front.
final linkedServicesProvider = Provider<List<LibraryService>>(
  (ref) => [
    for (final service in LibraryService.preferred)
      if (ref.watch(
        serviceLibraryProvider(service).select((state) => state.connected),
      ))
        service,
  ],
);

/// A song as the person keeps it at a service.
@immutable
class ServiceSong {
  const ServiceSong({
    required this.id,
    required this.rating,
    required this.places,
  });

  /// What the service calls it.
  final String id;
  final SongRating rating;

  /// The person's own playlists there.
  final List<SongPlace> places;

  ServiceSong copyWith({SongRating? rating, List<SongPlace>? places}) =>
      ServiceSong(
        id: id,
        rating: rating ?? this.rating,
        places: places ?? this.places,
      );

  ServiceSong _withPlace(String playlist, {required bool holds}) => copyWith(
    places: [
      for (final place in places)
        if (place.id == playlist)
          (id: place.id, name: place.name, holds: holds)
        else
          place,
    ],
  );
}

/// How a song stands at a service; null when the service does not have it.
final serviceSongProvider = AsyncNotifierProvider.autoDispose
    .family<
      ServiceSongNotifier,
      ServiceSong?,
      ({LibraryService service, Track track})
    >(ServiceSongNotifier.new, retry: (_, _) => null);

class ServiceSongNotifier extends AsyncNotifier<ServiceSong?> {
  ServiceSongNotifier(this._asked);

  final ({LibraryService service, Track track}) _asked;

  /// One change after the other, as a second tap takes the first one back.
  Future<void> _last = Future.value();

  LibraryService get _service => _asked.service;

  ServiceLibraryNotifier get _account =>
      ref.read(serviceLibraryProvider(_service).notifier);

  @override
  Future<ServiceSong?> build() => _account.talk((client) async {
    final id = (await client.find([_asked.track])).firstOrNull;
    if (id == null) return null;
    final standing = await client.editor.standing(id);
    return ServiceSong(
      id: id,
      rating: standing.rating,
      places: standing.places ?? await _places(id),
    );
  });

  /// The playlists as they were when the Library last read them, from
  /// a service that does not tell which have the song.
  Future<List<SongPlace>> _places(String id) async {
    final rows = [
      for (final row
          in ref.read(serviceLibraryProvider(_service)).library.playlists)
        if (row.editable) row,
    ];
    await ref.read(libraryCollectionsProvider.notifier).ensurePlaylistsLoaded([
      for (final row in rows) _service.localPlaylistId(row.id),
    ]);
    final library = ref.read(libraryCollectionsProvider);
    final song = _service.songId(id);
    bool holds(ServicePlaylist row) {
      final keys = row.keys.toSet();
      if (keys.contains(trackCollectionKey(_asked.track))) return true;
      final local = library.playlistById(_service.localPlaylistId(row.id));
      // The Library's has songs that only the person put there, too.
      return local?.tracks.any(
            (entry) => entry.track.id == song && keys.contains(entry.key),
          ) ??
          false;
    }

    return [
      for (final row in rows) (id: row.id, name: row.name, holds: holds(row)),
    ];
  }

  /// Shows [now] at once and asks the service for it with [ask], which gives
  /// the playlist that is another one then. Takes it back with [undo] and
  /// tells why when the service does not do it.
  Future<ServiceProblem?> _change(
    Future<String?> Function(ServiceClient client, String song) ask, {
    ServiceSong Function(ServiceSong song)? now,
    ServiceSong Function(ServiceSong song)? undo,
  }) async {
    final song = state.value;
    if (song == null) return null;
    if (now != null) state = AsyncData(now(song));
    final account = _account;
    final before = _last;
    final done = Completer<void>();
    _last = done.future;
    // It is done even when the person has moved on.
    final alive = ref.keepAlive();
    try {
      await before;
      final playlist = await account.talk((client) => ask(client, song.id));
      if (playlist != null) unawaited(account.reread(playlist));
      return null;
    } on ServiceException catch (error) {
      if (state.value case final song? when undo != null) {
        state = AsyncData(undo(song));
      }
      return error.problem;
    } finally {
      done.complete();
      alive.close();
    }
  }

  Future<ServiceProblem?> rate(SongRating rating) {
    final before = state.value?.rating;
    return _change(
      (client, song) async {
        await client.editor.rate(song, rating);
        return client.editor.likedId;
      },
      now: (song) => song.copyWith(rating: rating),
      undo: (song) => song.copyWith(rating: before),
    );
  }

  /// Puts the song into [playlist], or takes it out.
  Future<ServiceProblem?> keepIn(String playlist, {required bool holds}) =>
      _change(
        (client, song) async {
          holds
              ? await client.writer.addSongs(playlist, [song])
              : await client.editor.takeOut(playlist, song);
          return playlist;
        },
        now: (song) => song._withPlace(playlist, holds: holds),
        undo: (song) => song._withPlace(playlist, holds: !holds),
      );

  /// Makes the playlist [name] with the song in it.
  Future<ServiceProblem?> keepInNew(String name) =>
      _change((client, song) async {
        final playlist = await client.writer.makePlaylist(name);
        await client.writer.addSongs(playlist, [song]);
        if (state.value case final song?) {
          state = AsyncData(
            song.copyWith(
              places: [(id: playlist, name: name, holds: true), ...song.places],
            ),
          );
        }
        return playlist;
      });
}
