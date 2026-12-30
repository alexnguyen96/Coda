import 'package:flutter/foundation.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/utils/provider_resource_ids.dart';

/// One name for an album or playlist found online, by whichever way its page
/// was opened: with or without the source in front of its [id].
String onlineCollectionKey(String id, String? source) {
  final from = source?.trim() ?? '';
  return '${from.isNotEmpty ? from : legacyProviderIdFromResourceId(id) ?? ''}'
      ':${stripPrefixedResourceId(id.trim())}';
}

/// An album found online that the person added to the Library. Its songs are
/// kept beside it, so its page opens without asking the source again.
@immutable
class SavedAlbum {
  const SavedAlbum({
    required this.id,
    this.source,
    required this.name,
    this.artist = '',
    this.cover,
    this.year = '',
    this.count = 0,
    this.explicit = false,
    required this.added,
  });

  factory SavedAlbum.of({
    required String id,
    required String? source,
    required String name,
    required String artist,
    required String? cover,
    required List<Track> tracks,
    required DateTime added,
  }) {
    final date = tracks.firstOrNull?.releaseDate ?? '';
    return SavedAlbum(
      id: id,
      source: source,
      name: name,
      artist: artist,
      cover: cover ?? tracks.firstOrNull?.coverUrl,
      year: date.length < 4 ? '' : date.substring(0, 4),
      count: tracks.length,
      explicit: tracks.any((track) => track.isExplicit),
      added: added,
    );
  }

  static SavedAlbum? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    return SavedAlbum(
      id: id,
      source: text('source'),
      name: name,
      artist: text('artist') ?? '',
      cover: text('cover'),
      year: text('year') ?? '',
      count: json['count'] is int ? json['count'] as int : 0,
      explicit: json['explicit'] == true,
      added:
          DateTime.tryParse(text('added') ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  final String id;

  /// The extension it came from.
  final String? source;
  final String name;
  final String artist;
  final String? cover;
  final String year;
  final int count;
  final bool explicit;
  final DateTime added;

  String get key => onlineCollectionKey(id, source);

  Map<String, Object?> toJson() => {
    'id': id,
    'source': ?source,
    'name': name,
    if (artist.isNotEmpty) 'artist': artist,
    'cover': ?cover,
    if (year.isNotEmpty) 'year': year,
    if (count > 0) 'count': count,
    if (explicit) 'explicit': true,
    'added': added.toIso8601String(),
  };
}
