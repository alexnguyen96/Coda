import 'package:flutter/foundation.dart';
import 'package:mornye/models/track.dart';

/// What a music service has to show a person besides their library.
enum ServicePage {
  /// What the service picked for them.
  home,

  /// What they played there last.
  recent,

  /// What the artists they follow brought out.
  releases,

  /// What they play the most.
  most,
}

enum ServiceTileKind { song, album, playlist, artist }

/// One thing on a page of a service.
@immutable
class ServiceTile {
  const ServiceTile({
    required this.kind,
    required this.id,
    required this.name,
    this.about = '',
    this.cover,
    this.song,
  });

  ServiceTile.song(Track this.song)
    : kind = ServiceTileKind.song,
      id = song.id,
      name = song.name,
      about = song.artistName,
      cover = song.coverUrl;

  static ServiceTile? fromJson(Object? json) {
    if (json is! Map) return null;
    if (json['song'] case final Map<dynamic, dynamic> song) {
      return ServiceTile.song(Track.fromJson(Map<String, dynamic>.from(song)));
    }
    final kind = ServiceTileKind.values.asNameMap()[json['kind']];
    final id = json['id'], name = json['name'];
    if (kind == null || id is! String || name is! String) return null;
    return ServiceTile(
      kind: kind,
      id: id,
      name: name,
      about: json['about'] as String? ?? '',
      cover: json['cover'] as String?,
    );
  }

  final ServiceTileKind kind;

  /// With the service's scheme, as in `spotify:album:...`. A song goes by
  /// the id its [song] has.
  final String id;
  final String name;

  /// Who made it, or what it is about.
  final String about;
  final String? cover;

  /// Only of [ServiceTileKind.song].
  final Track? song;

  Map<String, dynamic> toJson() => song != null
      ? {'song': song!.toJson()}
      : {
          'kind': kind.name,
          'id': id,
          'name': name,
          if (about.isNotEmpty) 'about': about,
          'cover': ?cover,
        };
}

/// Things that belong together on a page.
@immutable
class ServiceShelf {
  const ServiceShelf({this.title = '', this.day, required this.tiles});

  static ServiceShelf? fromJson(Object? json) {
    if (json is! Map) return null;
    final tiles = [
      for (final tile in json['tiles'] as List? ?? const [])
        ?ServiceTile.fromJson(tile),
    ];
    if (tiles.isEmpty) return null;
    return ServiceShelf(
      title: json['title'] as String? ?? '',
      day: DateTime.tryParse('${json['day']}'),
      tiles: tiles,
    );
  }

  /// As the service calls it; empty when it does not.
  final String title;

  /// The day the things were played, in place of a [title].
  final DateTime? day;
  final List<ServiceTile> tiles;

  /// Whether it has nothing but songs.
  bool get isSongs => tiles.every((tile) => tile.kind == ServiceTileKind.song);

  Map<String, dynamic> toJson() => {
    if (title.isNotEmpty) 'title': title,
    'day': ?day?.toIso8601String(),
    'tiles': [for (final tile in tiles) tile.toJson()],
  };
}

/// What a page can be narrowed to. Without a [name] of the service, the app
/// knows the [id].
typedef ServiceTopic = ({String id, String name});

/// A page of a service, as far as it has been read.
@immutable
class ServiceFeed {
  const ServiceFeed({required this.shelves, this.topics = const [], this.rest});

  factory ServiceFeed.fromJson(Map<String, dynamic> json) => ServiceFeed(
    shelves: [
      for (final shelf in json['shelves'] as List? ?? const [])
        ?ServiceShelf.fromJson(shelf),
    ],
    topics: [
      for (final topic in json['topics'] as List? ?? const [])
        if (topic case {'id': final String id, 'name': final String name})
          (id: id, name: name),
    ],
    rest: json['rest'] as String?,
  );

  static const empty = ServiceFeed(shelves: []);

  final List<ServiceShelf> shelves;
  final List<ServiceTopic> topics;

  /// What leads to the rest of the page; null at its end.
  final String? rest;

  /// This page with what came [after]. The things of a day that is spread
  /// over two parts stay together.
  ServiceFeed followedBy(ServiceFeed after) {
    final shelves = [...this.shelves];
    for (final shelf in after.shelves) {
      final last = shelves.lastOrNull;
      if (last != null &&
          last.title == shelf.title &&
          last.day == shelf.day &&
          (shelf.day != null || shelf.title.isEmpty)) {
        shelves.last = ServiceShelf(
          title: last.title,
          day: last.day,
          tiles: [...last.tiles, ...shelf.tiles],
        );
      } else {
        shelves.add(shelf);
      }
    }
    return ServiceFeed(shelves: shelves, topics: topics, rest: after.rest);
  }

  Map<String, dynamic> toJson() => {
    'shelves': [for (final shelf in shelves) shelf.toJson()],
    if (topics.isNotEmpty)
      'topics': [
        for (final topic in topics) {'id': topic.id, 'name': topic.name},
      ],
    'rest': ?rest,
  };
}
