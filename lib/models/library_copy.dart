import 'package:flutter/foundation.dart';
import 'package:mornye/models/service_library.dart';

/// What of a library can be copied from one service to another.
enum LibraryCopyKind { favorites, albums, artists, playlists }

/// What a person wants copied from one service to the other.
@immutable
class LibraryCopyChoice {
  const LibraryCopyChoice({
    this.kinds = const {
      LibraryCopyKind.favorites,
      LibraryCopyKind.albums,
      LibraryCopyKind.playlists,
    },
    this.playlists,
    this.daily = false,
  });

  factory LibraryCopyChoice.fromJson(Object? json) {
    if (json is! Map) return const LibraryCopyChoice();
    final kinds = json['kinds'], playlists = json['playlists'];
    return LibraryCopyChoice(
      kinds: kinds is List
          ? {
              for (final name in kinds)
                ?LibraryCopyKind.values.asNameMap()[name],
            }
          : const LibraryCopyChoice().kinds,
      playlists: playlists is List
          ? playlists.whereType<String>().toSet()
          : null,
      daily: json['daily'] == true,
    );
  }

  final Set<LibraryCopyKind> kinds;

  /// The chosen playlists, by their ids at the service; null for all, also
  /// those made later.
  final Set<String>? playlists;

  /// Whether what is new is copied every day.
  final bool daily;

  /// Whether there is anything to copy.
  bool get isEmpty =>
      kinds.isEmpty ||
      kinds.length == 1 &&
          kinds.contains(LibraryCopyKind.playlists) &&
          playlists != null &&
          playlists!.isEmpty;

  LibraryCopyChoice copyWith({
    Set<LibraryCopyKind>? kinds,
    Set<String>? Function()? playlists,
    bool? daily,
  }) => LibraryCopyChoice(
    kinds: kinds ?? this.kinds,
    playlists: playlists == null ? this.playlists : playlists(),
    daily: daily ?? this.daily,
  );

  Map<String, Object?> toJson() => {
    'kinds': [for (final kind in kinds) kind.name],
    'playlists': ?playlists?.toList(),
    if (daily) 'daily': true,
  };
}

/// Something the other service does not have.
@immutable
class LibraryCopyMissing {
  const LibraryCopyMissing({
    required this.kind,
    required this.name,
    this.artist = '',
    this.playlist = '',
    required this.at,
  });

  static LibraryCopyMissing? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = LibraryCopyKind.values.asNameMap()[json['kind']];
    final name = json['name'];
    final at = DateTime.tryParse('${json['at']}');
    if (kind == null || name is! String || at == null) return null;
    return LibraryCopyMissing(
      kind: kind,
      name: name,
      artist: json['artist'] as String? ?? '',
      playlist: json['playlist'] as String? ?? '',
      at: at,
    );
  }

  final LibraryCopyKind kind;
  final String name;
  final String artist;

  /// The name of the playlist a song is missing in.
  final String playlist;

  /// When it was looked for last.
  final DateTime at;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'name': name,
    if (artist.isNotEmpty) 'artist': artist,
    if (playlist.isNotEmpty) 'playlist': playlist,
    'at': at.toIso8601String(),
  };
}

/// How the copy of one playlist stands.
class LibraryPlaylistCopy {
  LibraryPlaylistCopy({
    this.target,
    this.madeAt,
    this.making = false,
    this.revision,
    Set<String>? done,
  }) : done = done ?? {};

  factory LibraryPlaylistCopy.fromJson(Map<dynamic, dynamic> json) =>
      LibraryPlaylistCopy(
        target: json['target'] as String?,
        madeAt: DateTime.tryParse('${json['madeAt']}'),
        making: json['making'] == true,
        revision: json['revision'] as String?,
        done: {...?(json['done'] as List?)?.whereType<String>()},
      );

  /// Its id at the other service.
  String? target;

  /// When Coda made it there; null for one that was there before.
  DateTime? madeAt;

  /// Whether Coda asked for it and has not heard back, so that it may be
  /// there already.
  bool making;

  /// The state of the playlist that has been copied whole.
  String? revision;

  /// The songs that have been copied or were there, by their ids here. One
  /// that is taken out over there stays out.
  final Set<String> done;

  Map<String, Object?> toJson() => {
    'target': ?target,
    'madeAt': ?madeAt?.toIso8601String(),
    if (making) 'making': true,
    'revision': ?revision,
    'done': done.toList(),
  };
}

/// What has been copied from one service to the other, so that nothing is
/// copied twice and what a person takes out over there stays out.
class LibraryCopyRecord {
  LibraryCopyRecord({
    Map<LibraryCopyKind, Set<String>>? done,
    Map<String, LibraryPlaylistCopy>? playlists,
    Map<String, LibraryCopyMissing>? missing,
    this.copied = 0,
    this.open = false,
    this.startedAt,
    this.finishedAt,
    this.failedAt,
  }) : done = done ?? {},
       playlists = playlists ?? {},
       missing = missing ?? {};

  factory LibraryCopyRecord.fromJson(Map<String, dynamic> json) {
    final done = json['done'], playlists = json['playlists'];
    final missing = json['missing'];
    return LibraryCopyRecord(
      done: {
        if (done is Map)
          for (final kind in LibraryCopyKind.values)
            if (done[kind.name] case final List<dynamic> ids)
              kind: ids.whereType<String>().toSet(),
      },
      playlists: {
        if (playlists is Map)
          for (final MapEntry(:key, :value) in playlists.entries)
            if (value is Map) '$key': LibraryPlaylistCopy.fromJson(value),
      },
      missing: {
        if (missing is Map)
          for (final MapEntry(:key, :value) in missing.entries)
            '$key': ?LibraryCopyMissing.fromJson(value),
      },
      copied: json['copied'] as int? ?? 0,
      open: json['open'] == true,
      startedAt: DateTime.tryParse('${json['startedAt']}'),
      finishedAt: DateTime.tryParse('${json['finishedAt']}'),
      failedAt: DateTime.tryParse('${json['failedAt']}'),
    );
  }

  /// Songs, albums and artists, by their ids at the service they are from.
  final Map<LibraryCopyKind, Set<String>> done;

  /// By their ids at the service they are from.
  final Map<String, LibraryPlaylistCopy> playlists;

  /// By [missingKey].
  final Map<String, LibraryCopyMissing> missing;

  /// How many things Coda has put into the other library in all.
  int copied;

  /// Whether a copy began that neither ended nor was stopped by the person,
  /// so that it goes on by itself.
  bool open;
  DateTime? startedAt;

  /// When everything was copied last.
  DateTime? finishedAt;

  /// When a service failed at the copy that is [open].
  DateTime? failedAt;

  static String missingKey(
    LibraryCopyKind kind,
    String id, [
    String playlist = '',
  ]) => '${kind.name}|$playlist|$id';

  Set<String> of(LibraryCopyKind kind) => done[kind] ??= {};

  /// Copies the playlist called [id] anew the next time, as when the person
  /// deleted its copy and chooses it again.
  void forgetPlaylist(String id) {
    playlists.remove(id);
    missing.removeWhere(
      (key, _) => key.startsWith('${LibraryCopyKind.playlists.name}|$id|'),
    );
  }

  /// Looks for what was missing the next time.
  void lookAgain() {
    missing.clear();
    for (final copy in playlists.values) {
      copy.revision = null;
    }
  }

  Map<String, Object?> toJson() => {
    'done': {
      for (final MapEntry(:key, :value) in done.entries)
        key.name: value.toList(),
    },
    'playlists': {
      for (final MapEntry(:key, :value) in playlists.entries)
        key: value.toJson(),
    },
    'missing': {
      for (final MapEntry(:key, :value) in missing.entries) key: value.toJson(),
    },
    'copied': copied,
    if (open) 'open': true,
    'startedAt': ?startedAt?.toIso8601String(),
    'finishedAt': ?finishedAt?.toIso8601String(),
    'failedAt': ?failedAt?.toIso8601String(),
  };
}

/// Which services a library is copied between.
typedef LibraryCopyRoute = ({LibraryService from, LibraryService to});

/// Every way there is.
final libraryCopyRoutes = <LibraryCopyRoute>[
  for (final from in LibraryService.preferred)
    for (final to in LibraryService.preferred)
      if (from != to) (from: from, to: to),
];
