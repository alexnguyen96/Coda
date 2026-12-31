import 'package:flutter/foundation.dart';
import 'package:mornye/models/track.dart';

/// A music service a person already keeps a library at. Coda reads that
/// library to show it beside its own. It plays from the service only where
/// the person turns that on (`AppSettings.streamingServices`).
enum LibraryService {
  spotify('Spotify', 'spotify'),
  appleMusic('Apple Music', 'apple-music'),

  /// Its songs go by the ids they have in the extension of this name, which
  /// plays them.
  youtubeMusic('YouTube Music', 'youtube-music');

  const LibraryService(this.label, this.scheme);

  final String label;

  /// Where the album or the artist called [id] was read, or null when it is
  /// from elsewhere.
  static LibraryService? of(String id) => values
      .where((service) => id.startsWith('${service.scheme}:'))
      .firstOrNull;

  /// Starts the ids of what came from here, as in `spotify:album:...`.
  final String scheme;

  /// What Coda calls the song [id] of here.
  String songId(String id) =>
      this == youtubeMusic || id.startsWith('$scheme:') ? id : '$scheme:$id';

  /// Whether songs can be disliked there, and not only liked.
  bool get dislikes => this != spotify;

  /// Whether it lets Coda rename and delete playlists and take songs out of
  /// them. Apple only lets it add.
  bool get editsPlaylists => this != appleMusic;

  /// The id of the Library's own playlist that follows playlist [id]. Always
  /// the same one, so a sync that broke off never makes a second.
  String localPlaylistId(String id) => 'pl_${name}_$id';

  /// The service that the Library's own playlist [localId] follows, or null
  /// when it is the person's own.
  static LibraryService? ofPlaylist(String localId) => values
      .where((service) => localId.startsWith(service.localPlaylistId('')))
      .firstOrNull;

  /// Whose version of a thing shows where several have it, the first first.
  static const preferred = [appleMusic, spotify, youtubeMusic];
}

/// What a sync is reading.
enum ServiceStep { playlists, albums, artists, albumSongs }

DateTime? _date(Object? json) =>
    json is String ? DateTime.tryParse(json) : null;

/// How a playlist of the service stands in the Library.
enum PlaylistLink {
  /// The Library has a playlist that follows it.
  followed,

  /// The person deleted the Library's playlist, so it stays away.
  removed,

  /// The service names the playlist and keeps its songs to itself.
  withheld,

  /// The service failed to hand over the songs. Asked for again next time.
  unread,
}

@immutable
class ServicePlaylist {
  const ServicePlaylist({
    required this.id,
    required this.name,
    this.owner = '',
    this.cover,
    this.count = 0,
    this.revision,
    this.editable = false,
    this.link = PlaylistLink.followed,
    this.keys = const [],
    this.shownCover,
    this.added,
    this.readAt,
    this.blend = false,
  });

  static ServicePlaylist? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'];
    if (id is! String || name is! String) return null;
    return ServicePlaylist(
      id: id,
      name: name,
      owner: json['owner'] as String? ?? '',
      cover: json['cover'] as String?,
      count: json['count'] as int? ?? 0,
      revision: json['revision'] as String?,
      editable: json['editable'] == true,
      link:
          PlaylistLink.values.asNameMap()[json['link']] ??
          PlaylistLink.followed,
      keys: [...?(json['keys'] as List?)?.whereType<String>()],
      shownCover: json['shownCover'] as String?,
      added: _date(json['added']),
      readAt: _date(json['readAt']),
      blend: json['blend'] == true,
    );
  }

  final String id;
  final String name;
  final String owner;
  final String? cover;
  final int count;

  /// Changes when the songs do; null when the service does not tell.
  final String? revision;

  /// Whether the person may put songs into it there.
  final bool editable;
  final PlaylistLink link;

  /// The songs the service listed last, as the Library's entry keys. They
  /// tell the person's own changes from the service's.
  final List<String> keys;

  /// The picture last given to the Library's playlist.
  final String? shownCover;

  /// When it came to the library there; null when the service does not tell.
  final DateTime? added;

  /// When its songs were last read.
  final DateTime? readAt;

  /// Whether the service makes it from what several people play.
  final bool blend;

  /// How many songs it has, by the last look at them.
  int get songs => keys.isEmpty ? count : keys.length;

  ServicePlaylist copyWith({
    PlaylistLink? link,
    List<String>? keys,
    String? Function()? shownCover,
    String? Function()? revision,
    DateTime? readAt,
  }) => ServicePlaylist(
    id: id,
    name: name,
    owner: owner,
    cover: cover,
    count: count,
    revision: revision == null ? this.revision : revision(),
    editable: editable,
    link: link ?? this.link,
    keys: keys ?? this.keys,
    shownCover: shownCover == null ? this.shownCover : shownCover(),
    added: added,
    readAt: readAt ?? this.readAt,
    blend: blend,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (owner.isNotEmpty) 'owner': owner,
    'cover': ?cover,
    'count': count,
    'revision': ?revision,
    if (editable) 'editable': true,
    'link': link.name,
    'keys': keys,
    'shownCover': ?shownCover,
    'added': ?added?.toIso8601String(),
    'readAt': ?readAt?.toIso8601String(),
    if (blend) 'blend': true,
  };
}

@immutable
class ServiceAlbum {
  const ServiceAlbum({
    required this.id,
    required this.name,
    required this.artist,
    this.cover,
    this.year = '',
    this.count = 0,
    this.tracks = const [],
    this.added,
    this.readAt,
  });

  static ServiceAlbum? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'];
    if (id is! String || name is! String) return null;
    return ServiceAlbum(
      id: id,
      name: name,
      artist: json['artist'] as String? ?? '',
      cover: json['cover'] as String?,
      year: json['year'] as String? ?? '',
      count: json['count'] as int? ?? 0,
      added: _date(json['added']),
      readAt: _date(json['readAt']),
      tracks: [
        for (final track in json['tracks'] as List? ?? const [])
          if (track is Map) Track.fromJson(Map<String, dynamic>.from(track)),
      ],
    );
  }

  /// With the service's scheme, as in `spotify:album:...`.
  final String id;
  final String name;
  final String artist;
  final String? cover;
  final String year;

  /// How many songs the service says it has; 0 when it does not tell.
  final int count;

  /// Empty until they have been read, which takes longer than the list.
  final List<Track> tracks;

  /// When it came to the library there; null when the service does not tell.
  final DateTime? added;

  /// When its songs were last read.
  final DateTime? readAt;

  ServiceAlbum copyWith({List<Track>? tracks, DateTime? readAt}) =>
      ServiceAlbum(
        id: id,
        name: name,
        artist: artist,
        cover: cover,
        year: year,
        count: count,
        tracks: tracks ?? this.tracks,
        added: added,
        readAt: readAt ?? this.readAt,
      );

  /// An album is as explicit as any song on it.
  bool get explicit => tracks.any((track) => track.isExplicit);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'artist': artist,
    'cover': ?cover,
    if (year.isNotEmpty) 'year': year,
    if (count > 0) 'count': count,
    'added': ?added?.toIso8601String(),
    'readAt': ?readAt?.toIso8601String(),
    'tracks': [
      for (final track in tracks)
        track.toJson()..removeWhere((_, value) => value == null),
    ],
  };
}

@immutable
class ServiceArtist {
  const ServiceArtist({
    required this.id,
    required this.name,
    this.picture,
    this.added,
  });

  static ServiceArtist? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'];
    if (id is! String || name is! String) return null;
    return ServiceArtist(
      id: id,
      name: name,
      picture: json['picture'] as String?,
      added: _date(json['added']),
    );
  }

  final String id;
  final String name;
  final String? picture;

  /// When they were followed; null when the service does not tell.
  final DateTime? added;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'picture': ?picture,
    'added': ?added?.toIso8601String(),
  };
}

/// What a person keeps at one service, as it was at [syncedAt].
@immutable
class ServiceLibrary {
  const ServiceLibrary({
    this.startedAt,
    this.syncedAt,
    this.playlists = const [],
    this.albums = const [],
    this.artists = const [],
  });

  factory ServiceLibrary.fromJson(Map<String, dynamic> json) {
    List<T> read<T>(String key, T? Function(Object? json) of) => [
      for (final row in json[key] as List? ?? const []) ?of(row),
    ];
    return ServiceLibrary(
      startedAt: _date(json['startedAt']),
      syncedAt: DateTime.tryParse('${json['syncedAt']}'),
      playlists: read('playlists', ServicePlaylist.fromJson),
      albums: read('albums', ServiceAlbum.fromJson),
      artists: read('artists', ServiceArtist.fromJson),
    );
  }

  static const empty = ServiceLibrary();

  /// When the last sync began. One that broke off left [syncedAt] before it.
  final DateTime? startedAt;
  final DateTime? syncedAt;
  final List<ServicePlaylist> playlists;
  final List<ServiceAlbum> albums;
  final List<ServiceArtist> artists;

  /// How many playlists the service failed to hand over.
  int get unread =>
      playlists.where((row) => row.link == PlaylistLink.unread).length;

  bool get isEmpty => playlists.isEmpty && albums.isEmpty && artists.isEmpty;

  /// The same, as if [playlists] had not been read for a long time.
  ServiceLibrary outdated(Set<String> playlists) => copyWith(
    playlists: [
      for (final row in this.playlists)
        playlists.contains(row.id)
            ? row.copyWith(readAt: DateTime(0), revision: () => null)
            : row,
    ],
  );

  ServiceLibrary copyWith({
    DateTime? startedAt,
    DateTime? syncedAt,
    List<ServicePlaylist>? playlists,
    List<ServiceAlbum>? albums,
    List<ServiceArtist>? artists,
  }) => ServiceLibrary(
    startedAt: startedAt ?? this.startedAt,
    syncedAt: syncedAt ?? this.syncedAt,
    playlists: playlists ?? this.playlists,
    albums: albums ?? this.albums,
    artists: artists ?? this.artists,
  );

  Map<String, Object?> toJson() => {
    'startedAt': ?startedAt?.toIso8601String(),
    'syncedAt': ?syncedAt?.toIso8601String(),
    'playlists': [for (final row in playlists) row.toJson()],
    'albums': [for (final row in albums) row.toJson()],
    'artists': [for (final row in artists) row.toJson()],
  };
}
