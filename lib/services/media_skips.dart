import 'package:flutter/foundation.dart';
import 'package:mornye/models/episode_part.dart';
import 'package:mornye/services/playable_media.dart';

/// A part of an item to jump over.
@immutable
class MediaSkip {
  const MediaSkip({
    required this.id,
    required this.start,
    required this.end,
    required this.part,
  });

  final String id;
  final Duration start;
  final Duration end;
  final EpisodePart part;

  @override
  bool operator ==(Object other) =>
      other is MediaSkip &&
      other.id == id &&
      other.start == start &&
      other.end == end &&
      other.part == part;

  @override
  int get hashCode => Object.hash(id, start, end, part);

  @override
  String toString() => 'MediaSkip($id, $start to $end, ${part.name})';
}

/// Finds the parts of [media], which plays for [length], to jump over; null
/// when they cannot be looked up now.
typedef MediaSkipLoader =
    Future<List<MediaSkip>?> Function(PlayableMedia media, Duration length);

/// Where the player asks what to jump over in a podcast episode.
class MediaSkips {
  MediaSkips();

  static final instance = MediaSkips();

  /// Null while nothing is skipped.
  MediaSkipLoader? loader;
}
