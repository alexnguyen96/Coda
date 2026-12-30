import 'dart:async';

import 'package:mornye/models/library_copy.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('LibraryCopier');

/// A copy could not go on, because of [service].
class LibraryCopyFailure implements Exception {
  const LibraryCopyFailure(this.service, this.cause);

  final LibraryService service;
  final ServiceException cause;

  /// Whether it says something about one request only.
  bool get passing => cause.problem.passing;

  @override
  String toString() => '${service.label}: $cause';
}

/// The person stopped the copy.
class LibraryCopyStopped implements Exception {
  const LibraryCopyStopped();
}

/// How far a copy is with one kind of thing; [playlist] is the one it is at.
typedef LibraryCopyProgress = ({
  LibraryCopyKind kind,
  String playlist,
  int done,
  int total,
});

/// The songs a list has at a service, to tell whether one of another service
/// is there already.
class _Songs {
  _Songs(Iterable<Track> tracks) {
    for (final track in tracks) {
      ids.add(plainId(track.id));
      if (_code(track) case final code?) _codes.add(code);
      (_named[_name(track)] ??= []).add(track);
    }
  }

  final ids = <String>{};
  final _codes = <String>{};
  final _named = <String, List<Track>>{};

  /// What a service calls a song, without the scheme Coda puts before it.
  static String plainId(String id) => id.split(':').last;

  static String? _code(Track track) {
    final code = track.isrc?.trim().toUpperCase() ?? '';
    return code.isEmpty ? null : code;
  }

  static final _signs = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static String _name(Track track) =>
      track.name.toLowerCase().replaceAll(_signs, '');

  /// Whether [track] is there: the same recording, or one with its title and
  /// artist that is as long.
  bool has(Track track) =>
      (_code(track) != null && _codes.contains(_code(track))) ||
      (_named[_name(track)] ?? const []).any(
        (other) =>
            (other.duration - track.duration).abs() <= 3 &&
            isSameSong(track, other.name, other.artistName.split(', ')),
      );
}

/// Copies what is new in a person's library at one service to another. It
/// only ever adds: what the person takes out at one stays at the other.
///
/// Everything done goes into [record] as it happens, so that a copy that
/// broke off goes on where it stopped. An answer that was lost does no harm
/// either, as what the other library has is read before anything is added.
class LibraryCopier {
  LibraryCopier({
    required this.route,
    required this.from,
    required this.to,
    required this.source,
    required this.target,
    required this.choice,
    required this.record,
    required this.back,
    this.links = const {},
    required this.save,
    required this.stopped,
    this.onProgress,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final LibraryCopyRoute route;
  final ServiceClient from;
  final ServiceClient to;

  /// The two libraries as they were read last.
  final ServiceLibrary source;
  final ServiceLibrary target;
  final LibraryCopyChoice choice;
  final LibraryCopyRecord record;

  /// What has been copied the other way.
  final LibraryCopyRecord back;

  /// Playlists that are at both services already, by their ids at [from].
  final Map<String, String> links;

  /// Puts [record] and [back] away.
  final Future<void> Function() save;
  final bool Function() stopped;
  final void Function(LibraryCopyProgress progress)? onProgress;
  final DateTime Function() _now;

  /// How many songs are looked for, and then added, at once.
  static const _songsAtOnce = 25;
  static const _othersAtOnce = 10;

  /// What a service did not have is asked for again after so long.
  static const _missingLasts = Duration(days: 30);

  /// A playlist Coda has just made may not be listed yet.
  static const _listedWithin = Duration(minutes: 30);

  /// So many playlists that fail one after the other mean that a service is
  /// in trouble itself.
  static const _patience = 3;

  LibraryCopyFailure? _fault;

  /// The playlists made just now, which have no songs yet.
  final _made = <String>{};

  void _check() {
    if (stopped()) throw const LibraryCopyStopped();
  }

  Future<T> _ask<T>(LibraryService service, Future<T> Function() ask) async {
    _check();
    try {
      return await ask();
    } on ServiceException catch (error) {
      throw LibraryCopyFailure(service, error);
    }
  }

  Future<T> _read<T>(Future<T> Function(ServiceClient from) ask) =>
      _ask(route.from, () => ask(from));

  Future<T> _write<T>(Future<T> Function(ServiceClient to) ask) =>
      _ask(route.to, () => ask(to));

  /// Copies everything chosen. Throws a [LibraryCopyFailure] when something
  /// is left to do, and [LibraryCopyStopped].
  Future<void> run() async {
    for (final kind in LibraryCopyKind.values) {
      if (!choice.kinds.contains(kind)) continue;
      try {
        await switch (kind) {
          LibraryCopyKind.favorites => _favorites(),
          LibraryCopyKind.albums => _albums(),
          LibraryCopyKind.artists => _artists(),
          LibraryCopyKind.playlists => _playlists(),
        };
      } on LibraryCopyFailure catch (failure) {
        _passOver(failure);
      }
    }
    if (_fault case final fault?) throw fault;
  }

  /// Leaves what failed for another time, unless the rest would fail too.
  void _passOver(LibraryCopyFailure failure) {
    if (!failure.passing) throw failure;
    _log.w('Passed over a part: $failure');
    _fault ??= failure;
  }

  void _tell(LibraryCopyKind kind, int done, int total, [String of = '']) =>
      onProgress?.call((kind: kind, playlist: of, done: done, total: total));

  /// Whether [key] was looked for lately without being found.
  bool _isMissing(String key) {
    final missing = record.missing[key];
    return missing != null && _now().difference(missing.at) < _missingLasts;
  }

  Future<void> _favorites() async {
    final marked = await _read((from) => from.writer.favorites());
    await _songs(
      LibraryCopyKind.favorites,
      // The one marked last is to be the last here too.
      marked.reversed,
      done: record.of(LibraryCopyKind.favorites),
      there: () => _write((to) => to.writer.favorites()),
      add: (songs) => _write((to) => to.writer.addFavorites(songs)),
      back: back.of(LibraryCopyKind.favorites),
    );
  }

  /// Adds those of [songs] that are neither [done] nor [there]. What is found
  /// goes into [back] too, so that it is not copied the other way.
  Future<void> _songs(
    LibraryCopyKind kind,
    Iterable<Track> songs, {
    required Set<String> done,
    required Future<List<Track>> Function() there,
    required Future<void> Function(List<String> songs) add,
    required Set<String> back,
    ServicePlaylist? playlist,
  }) async {
    final name = playlist?.name ?? '';
    String keyOf(Track track) =>
        LibraryCopyRecord.missingKey(kind, track.id, playlist?.id ?? '');
    final fresh = <String, Track>{
      for (final track in songs)
        if (track.id.isNotEmpty &&
            !done.contains(track.id) &&
            !_isMissing(keyOf(track)))
          track.id: track,
    };
    if (fresh.isEmpty) return;
    _tell(kind, 0, fresh.length, name);
    final present = _Songs(await there());
    final wanted = <Track>[];
    for (final track in fresh.values) {
      if (present.has(track)) {
        done.add(track.id);
        record.missing.remove(keyOf(track));
      } else {
        wanted.add(track);
      }
    }
    var finished = fresh.length - wanted.length;
    if (wanted.isEmpty) return save();
    for (final part in inParts(wanted, _songsAtOnce)) {
      _tell(kind, finished, fresh.length, name);
      final found = await _write((to) => to.find(part));
      final adds = <String>[];
      for (final id in found.nonNulls) {
        if (present.ids.add(_Songs.plainId(id))) adds.add(id);
      }
      if (adds.isNotEmpty) await add(adds);
      record.copied += adds.length;
      back.addAll(found.nonNulls.map(_ownId));
      for (final (index, track) in part.indexed) {
        if (found[index] != null) {
          done.add(track.id);
          record.missing.remove(keyOf(track));
        } else {
          record.missing[keyOf(track)] = LibraryCopyMissing(
            kind: kind,
            name: track.name,
            artist: track.artistName,
            playlist: name,
            at: _now(),
          );
        }
      }
      finished += part.length;
      await save();
    }
    _tell(kind, finished, fresh.length, name);
  }

  /// A song found at the other service as Coda calls it.
  String _ownId(String id) {
    final scheme = '${route.to.scheme}:';
    return id.startsWith(scheme) ? id : '$scheme$id';
  }

  Future<void> _albums() async {
    const kind = LibraryCopyKind.albums;
    final done = record.of(kind);
    final there = <String, List<ServiceAlbum>>{};
    for (final album in target.albums) {
      (there[albumMatchKey(album.name, album.artist)] ??= []).add(album);
    }
    AlbumFacts facts(ServiceAlbum album) =>
        (year: album.year, tracks: album.tracks);
    String keyOf(ServiceAlbum album) =>
        LibraryCopyRecord.missingKey(kind, album.id);
    final wanted = <ServiceAlbum>[];
    for (final album in source.albums) {
      if (done.contains(album.id) || _isMissing(keyOf(album))) continue;
      final same = there[albumMatchKey(album.name, album.artist)];
      if (same != null &&
          same.any((other) => sameAlbum(facts(other), facts(album)))) {
        done.add(album.id);
      } else {
        wanted.add(album);
      }
    }
    var finished = 0;
    // The newest last, as it comes first in a library.
    for (final part in inParts(wanted.reversed.toList(), _othersAtOnce)) {
      _tell(kind, finished, wanted.length);
      final bare = [
        for (final album in part)
          if (album.tracks.isEmpty) album,
      ];
      final full = {
        if (bare.isNotEmpty)
          for (final album in await _read((from) => from.withSongs(bare)))
            album.id: album,
      };
      final adds = <String>{};
      for (final album in part) {
        final whole = full[album.id] ?? album;
        final offer = await _write((to) => to.writer.findAlbum(whole));
        if (offer == null) {
          record.missing[keyOf(album)] = LibraryCopyMissing(
            kind: kind,
            name: album.name,
            artist: album.artist,
            at: _now(),
          );
          continue;
        }
        record.missing.remove(keyOf(album));
        // A song or two of an album make one in a library too, which does
        // not ask for all of it.
        final own = whole.tracks.isEmpty ? whole.count : whole.tracks.length;
        if (own == 0 || own * 2 >= offer.count) adds.add(offer.id);
      }
      if (adds.isNotEmpty) {
        await _write((to) => to.writer.addAlbums(adds.toList()));
      }
      record.copied += adds.length;
      done.addAll([
        for (final album in part)
          if (!record.missing.containsKey(keyOf(album))) album.id,
      ]);
      finished += part.length;
      await save();
    }
  }

  Future<void> _artists() async {
    const kind = LibraryCopyKind.artists;
    final done = record.of(kind);
    final there = {
      for (final artist in target.artists) artistMatchKey(artist.name),
    };
    String keyOf(ServiceArtist artist) =>
        LibraryCopyRecord.missingKey(kind, artist.id);
    final wanted = <ServiceArtist>[];
    for (final artist in source.artists) {
      if (done.contains(artist.id) || _isMissing(keyOf(artist))) continue;
      if (there.contains(artistMatchKey(artist.name))) {
        done.add(artist.id);
      } else {
        wanted.add(artist);
      }
    }
    if (wanted.isEmpty) return;
    // A song leads to the right one of two artists with the same name.
    final songs = <String, Track>{};
    for (final album in source.albums) {
      for (final track in album.tracks) {
        for (final name in track.artistName.split(RegExp(r',\s*|\s+&\s+'))) {
          songs.putIfAbsent(artistMatchKey(name), () => track);
        }
      }
    }
    var finished = 0;
    for (final part in inParts(wanted.reversed.toList(), _othersAtOnce)) {
      _tell(kind, finished, wanted.length);
      final adds = <String>{};
      for (final artist in part) {
        final id = await _write(
          (to) => to.writer.findArtist(
            artist.name,
            song: songs[artistMatchKey(artist.name)],
          ),
        );
        if (id == null) {
          record.missing[keyOf(artist)] = LibraryCopyMissing(
            kind: kind,
            name: artist.name,
            at: _now(),
          );
        } else {
          record.missing.remove(keyOf(artist));
          adds.add(id);
        }
      }
      if (adds.isNotEmpty) {
        await _write((to) => to.writer.addArtists(adds.toList()));
      }
      record.copied += adds.length;
      done.addAll([
        for (final artist in part)
          if (!record.missing.containsKey(keyOf(artist))) artist.id,
      ]);
      finished += part.length;
      await save();
    }
  }

  /// The playlists there are to copy.
  static List<ServicePlaylist> playlistsOf(ServiceLibrary library) => [
    for (final playlist in library.playlists)
      // The songs with a heart are favorites, no playlist.
      if (playlist.id != SpotifyClient.likedId &&
          playlist.link != PlaylistLink.withheld &&
          playlist.link != PlaylistLink.removed)
        playlist,
  ];

  Future<void> _playlists() async {
    final wanted = [
      for (final playlist in playlistsOf(source).reversed)
        if (choice.playlists?.contains(playlist.id) ?? true) playlist,
    ];
    var failed = 0;
    for (final (index, playlist) in wanted.indexed) {
      _tell(LibraryCopyKind.playlists, index, wanted.length);
      try {
        await _playlist(playlist);
        failed = 0;
      } on LibraryCopyFailure catch (failure) {
        _passOver(failure);
        if (++failed >= _patience) return;
      }
    }
  }

  Future<void> _playlist(ServicePlaylist playlist) async {
    final copy = record.playlists[playlist.id] ??= LibraryPlaylistCopy();
    if (copy.target == null) {
      if (links[playlist.id] case final twin?) {
        // Someone else's playlist is there as it is.
        if (!_listed(twin, editable: true)) return;
        copy.target = twin;
      }
    } else if (!_listed(copy.target!) && !_justMade(copy)) {
      // The person deleted it over there.
      return;
    }
    final revision = playlist.revision;
    if (copy.target != null &&
        revision != null &&
        revision == copy.revision &&
        !_looksAgain(playlist)) {
      return;
    }
    final songs = await _read((from) => from.playlistTracks(playlist));
    if (songs == null) return;
    copy.target ??= await _make(playlist, copy);
    final id = copy.target!;
    await _songs(
      LibraryCopyKind.playlists,
      songs,
      done: copy.done,
      playlist: playlist,
      there: () async {
        if (_made.contains(id)) return const [];
        final songs = await _write(
          (to) =>
              to.playlistTracks(ServicePlaylist(id: id, name: playlist.name)),
        );
        return songs ?? const [];
      },
      add: (songs) => _write((to) => to.writer.addSongs(id, songs)),
      back: (back.playlists[id] ??= LibraryPlaylistCopy(
        target: playlist.id,
      )).done,
    );
    copy.revision = revision;
    await save();
  }

  /// Whether a song of [playlist] that was missing is due for another look.
  bool _looksAgain(ServicePlaylist playlist) {
    final prefix = LibraryCopyRecord.missingKey(
      LibraryCopyKind.playlists,
      '',
      playlist.id,
    );
    return record.missing.keys.any(
      (key) => key.startsWith(prefix) && !_isMissing(key),
    );
  }

  bool _listed(String id, {bool editable = false}) => target.playlists.any(
    (playlist) => playlist.id == id && (!editable || playlist.editable),
  );

  bool _justMade(LibraryPlaylistCopy copy) {
    final at = copy.madeAt;
    final read = target.syncedAt;
    return at != null && (read == null || read.isBefore(at.add(_listedWithin)));
  }

  Future<String> _make(
    ServicePlaylist playlist,
    LibraryPlaylistCopy copy,
  ) async {
    final name = playlist.name.trim().isEmpty
        ? route.from.label
        : playlist.name.trim();
    if (copy.making) {
      // It was asked for before, and the answer was lost.
      final linked = {
        for (final other in record.playlists.values) ?other.target,
      };
      final listed = await _write((to) => to.playlists());
      final made = listed
          .where(
            (other) =>
                other.name.trim() == name &&
                other.editable &&
                other.count == 0 &&
                !linked.contains(other.id),
          )
          .firstOrNull;
      if (made != null) {
        copy.making = false;
        return made.id;
      }
    }
    copy.making = true;
    await save();
    final id = await _write((to) => to.writer.makePlaylist(name));
    copy
      ..making = false
      ..madeAt = _now()
      ..target = id;
    _made.add(id);
    await save();
    return id;
  }
}
