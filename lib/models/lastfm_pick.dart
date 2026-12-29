import 'package:flutter/foundation.dart';
import 'package:mornye/models/track.dart';

enum LastfmPickKind { artist, album, song }

/// Something ListenBrainz or Last.fm put on Home: an artist, an album or a song by name,
/// with what a catalog added so it can be shown and opened.
@immutable
class LastfmPick {
  const LastfmPick({
    required this.kind,
    required this.name,
    this.artist = '',
    this.album = '',
    this.image,
    this.plays = 0,
    this.yearsAgo = 0,
    this.date,
    this.catalogId,
    this.isrc,
    this.preview,
    this.seconds = 0,
    this.explicit = false,
  });

  /// Null for anything a newer or a damaged store holds.
  static LastfmPick? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = LastfmPickKind.values.asNameMap()[json['kind']];
    final name = json['name'];
    if (kind == null || name is! String || name.isEmpty) return null;
    String text(String key) => json[key] is String ? json[key] as String : '';
    String? filled(String key) => text(key).isEmpty ? null : text(key);
    int number(String key) => json[key] is int ? json[key] as int : 0;
    return LastfmPick(
      kind: kind,
      name: name,
      artist: text('artist'),
      album: text('album'),
      image: filled('image'),
      plays: number('plays'),
      yearsAgo: number('years'),
      date: DateTime.tryParse(text('date')),
      catalogId: filled('id'),
      isrc: filled('isrc'),
      preview: filled('preview'),
      seconds: number('seconds'),
      explicit: json['explicit'] == true,
    );
  }

  final LastfmPickKind kind;
  final String name;

  /// Empty for an artist.
  final String artist;

  /// The album a song is on, when known.
  final String album;
  final String? image;

  /// How often the listener played it, or 0.
  final int plays;

  /// How many years back it was heard, or 0.
  final int yearsAgo;

  /// The day a release came or comes out.
  final DateTime? date;

  /// A song's number in the open catalog downloads are matched with.
  final String? catalogId;
  final String? isrc;
  final String? preview;
  final int seconds;
  final bool explicit;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'name': name,
    if (artist.isNotEmpty) 'artist': artist,
    if (album.isNotEmpty) 'album': album,
    'image': ?image,
    if (plays > 0) 'plays': plays,
    if (yearsAgo > 0) 'years': yearsAgo,
    'date': ?date?.toIso8601String(),
    'id': ?catalogId,
    'isrc': ?isrc,
    'preview': ?preview,
    if (seconds > 0) 'seconds': seconds,
    if (explicit) 'explicit': true,
  };

  /// A song as the rest of the app downloads and lists songs.
  Track toTrack() => Track(
    id: catalogId == null ? '' : 'deezer:$catalogId',
    name: name,
    artistName: artist,
    albumName: album,
    coverUrl: image,
    isrc: isrc,
    previewUrl: preview,
    duration: seconds,
    explicit: explicit ? true : null,
  );
}

/// The shelves ListenBrainz or Last.fm fills on Home.
enum LastfmShelf {
  albums(Duration(hours: 20)),
  artists(Duration(hours: 20)),
  songs(Duration(hours: 12)),
  releases(Duration(hours: 12)),
  recent(Duration(minutes: 10)),
  blast(Duration(hours: 12)),
  topAlbums(Duration(hours: 6)),
  topArtists(Duration(hours: 6)),
  topSongs(Duration(hours: 6)),
  charts(Duration(hours: 12));

  const LastfmShelf(this.lifetime);

  /// How long what was found is shown before it is looked up again.
  final Duration lifetime;
}
