import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('LibraryTwins');

final _albumKeys = Expando<String>();

String _albumKeyOf(Object album) => _albumKeys[album] ??= switch (album) {
  ServiceAlbum(:final name, :final artist) ||
  SavedAlbum(:final name, :final artist) => albumMatchKey(name, artist),
  _ => throw ArgumentError.value(album),
};

AlbumFacts _factsOf(Object album) => switch (album) {
  ServiceAlbum(:final year, :final tracks) => (year: year, tracks: tracks),
  SavedAlbum(:final year) => (year: year, tracks: const []),
  _ => throw ArgumentError.value(album),
};

/// What a service or the person's own online albums need not show in the
/// Library, as a service before them has it: ids of albums and artists, and
/// [SavedAlbum.key]s.
typedef RepeatedRows = ({
  Set<String> albums,
  Set<String> artists,
  Set<String> saved,
});

final repeatedRowsProvider = Provider<RepeatedRows>((ref) {
  final libraries = [
    for (final service in LibraryService.preferred)
      ref.watch(serviceLibraryProvider(service).select((s) => s.library)),
  ];
  final albums = repeatedItems<Object>(
    [
      for (final library in libraries) library.albums,
      ref.watch(savedAlbumsProvider),
    ],
    keyOf: _albumKeyOf,
    same: (a, b) => sameAlbum(_factsOf(a), _factsOf(b)),
  );
  final artists = repeatedItems([
    for (final library in libraries) library.artists,
  ], keyOf: (artist) => artistMatchKey(artist.name));
  return (
    albums: {for (final album in albums.whereType<ServiceAlbum>()) album.id},
    artists: {for (final artist in artists) artist.id},
    saved: {for (final album in albums.whereType<SavedAlbum>()) album.key},
  );
});

/// The playlists that more than one service has.
final playlistTwinsProvider = Provider<List<PlaylistTwins>>(
  (ref) => playlistTwins(
    ref.watch(libraryCollectionsProvider.select((s) => s.playlists)),
  ),
);

/// Which service's version of such a playlist the Library shows.
@immutable
class PlaylistSource {
  const PlaylistSource({this.service, this.picked = const {}});

  /// For all of them; null until one is chosen, for the first of
  /// [LibraryService.preferred].
  final LibraryService? service;

  /// The versions chosen for one playlist alone, by their Library ids.
  final Set<String> picked;

  /// The id of the version of [twins] that shows. [filled] tells whether one
  /// has songs: an empty version only shows where it was picked.
  String shown(PlaylistTwins twins, bool Function(String id) filled) {
    for (final id in twins.values) {
      if (picked.contains(id)) return id;
    }
    final ids = [
      ?twins[service],
      for (final service in LibraryService.preferred) ?twins[service],
    ];
    return ids.firstWhere(filled, orElse: () => ids.first);
  }
}

final playlistSourceProvider =
    NotifierProvider<PlaylistSourceNotifier, PlaylistSource>(
      PlaylistSourceNotifier.new,
    );

class PlaylistSourceNotifier extends Notifier<PlaylistSource> {
  static const prefsKey = 'playlist_source';
  Future<void>? _loading;

  @override
  PlaylistSource build() {
    _loading = _load();
    return const PlaylistSource();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefsKey);
      if (saved == null || !ref.mounted) return;
      state = _read(jsonDecode(saved));
    } catch (error) {
      _log.w('Ignoring the saved playlist source: ${error.runtimeType}');
    }
  }

  static PlaylistSource _read(Object? json) => PlaylistSource(
    service: json is Map
        ? LibraryService.values.asNameMap()[json['service']]
        : null,
    picked: {
      if (json case {'picked': final List<dynamic> picked})
        for (final id in picked)
          if (id is String) id,
    },
  );

  /// Shows [service]'s version of every playlist, also of those that had one
  /// chosen for them alone.
  Future<void> useEverywhere(LibraryService service) =>
      _set((_) => PlaylistSource(service: service));

  /// Shows the version called [id] of one of the playlists, of the [twins].
  Future<void> pick(String id, PlaylistTwins twins) => _set(
    (state) => PlaylistSource(
      service: state.service,
      picked: {...state.picked.difference(twins.values.toSet()), id},
    ),
  );

  Future<void> _set(PlaylistSource Function(PlaylistSource state) next) async {
    await _loading;
    if (!ref.mounted) return;
    state = next(state);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        prefsKey,
        jsonEncode({
          'service': ?state.service?.name,
          'picked': state.picked.toList(),
        }),
      );
    } catch (error) {
      _log.w('Could not save the playlist source: ${error.runtimeType}');
    }
  }

  /// Takes over the choice of a backup. A damaged one changes nothing.
  Future<void> restoreFromBackup(String saved) async {
    final PlaylistSource next;
    try {
      next = _read(jsonDecode(saved));
    } on FormatException {
      return;
    }
    await _set((_) => next);
  }
}

/// The playlists the Library leaves out, as another service's version of
/// them shows.
final hiddenPlaylistsProvider = Provider<Set<String>>((ref) {
  final twins = ref.watch(playlistTwinsProvider);
  if (twins.isEmpty) return const {};
  final source = ref.watch(playlistSourceProvider);
  final library = ref.read(libraryCollectionsProvider);
  bool filled(String id) => (library.playlistById(id)?.trackCount ?? 0) > 0;
  return {
    for (final twin in twins)
      ...twin.values.toSet()..remove(source.shown(twin, filled)),
  };
});

/// The Library's lists with each playlist in them once.
final shownCollectionsProvider = Provider<LibraryCollectionsState>(
  (ref) => ref
      .watch(libraryCollectionsProvider)
      .withoutPlaylists(ref.watch(hiddenPlaylistsProvider)),
);

/// The Library's playlists, each once.
final shownPlaylistsProvider = Provider<List<UserPlaylistCollection>>(
  (ref) => ref.watch(shownCollectionsProvider.select((s) => s.playlists)),
);

/// [ids] and the hidden versions of the same playlists, which would take
/// their place in the Library if they were deleted alone.
Set<String> withHiddenVersions(
  Iterable<String> ids,
  List<PlaylistTwins> twins,
) => {
  ...ids,
  for (final twin in twins)
    if (twin.values.any(ids.contains)) ...twin.values,
};
