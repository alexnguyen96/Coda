import 'package:flutter/foundation.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/utils/int_utils.dart';

/// The music video of a song, as an extension answered: its picture, and the
/// sound the song is lined up with.
@immutable
class SongClip {
  const SongClip({
    required this.extensionId,
    required this.id,
    required this.picture,
    required this.sound,
    this.title = '',
    this.artist = '',
    this.width,
    this.height,
  });

  /// Reads the answer of [extensionId]; throws a [SongStreamException] when
  /// it has no address to open.
  factory SongClip.fromReply(
    String extensionId,
    Map<String, dynamic> reply, {
    required DateTime now,
  }) {
    final sound = reply['sound'];
    SongStream stream(Object? fields) => SongStream.fromReply({
      'provider': extensionId,
      'stream': fields,
    }, now: now);
    final picture = stream(reply);
    return SongClip(
      extensionId: extensionId,
      id: '${reply['id'] ?? ''}',
      title: '${reply['title'] ?? ''}'.trim(),
      artist: '${reply['artist'] ?? ''}'.trim(),
      picture: SongStream(
        url: picture.url,
        isHls: picture.isHls,
        headers: picture.headers,
        // The relay names a song's file by its kind; this is no song.
        mimeType: picture.mimeType,
        container: picture.isHls ? null : 'mp4',
        duration: picture.duration,
        expiresAt: picture.expiresAt,
        rangeBytes: picture.rangeBytes,
        provider: extensionId,
        playsOnly: true,
      ),
      sound: stream(sound),
      width: readPositiveInt(reply['width']),
      height: readPositiveInt(reply['height']),
    );
  }

  final String extensionId;
  final String id;
  final String title;
  final String artist;
  final SongStream picture;
  final SongStream sound;
  final int? width;
  final int? height;

  Duration? get duration => picture.duration ?? sound.duration;
}

/// A run of the song and where the clip has it.
@immutable
class SongClipPart {
  const SongClipPart({
    required this.song,
    required this.clip,
    required this.length,
  });

  final Duration song;
  final Duration clip;
  final Duration length;

  Duration get end => song + length;

  @override
  bool operator ==(Object other) =>
      other is SongClipPart &&
      other.song == song &&
      other.clip == clip &&
      other.length == length;

  @override
  int get hashCode => Object.hash(song, clip, length);

  @override
  String toString() => '$song+$length at $clip';
}

/// Which moment of the clip belongs to which of the song. The clip may open
/// with a scene, pause the song for one, or leave a verse out.
@immutable
class SongClipMap {
  const SongClipMap(this.parts);

  /// The clip runs as the song does.
  SongClipMap.same(Duration length)
    : parts = [
        SongClipPart(song: Duration.zero, clip: Duration.zero, length: length),
      ];

  /// Reads the pieces `[song, clip, length]` in milliseconds; null when they
  /// are none.
  static SongClipMap? fromJson(Object? json) {
    if (json is! List || json.isEmpty) return null;
    final parts = <SongClipPart>[];
    for (final part in json) {
      if (part is! List || part.length != 3) return null;
      final numbers = [
        for (final number in part)
          if (number is num) Duration(milliseconds: number.round()),
      ];
      if (numbers.length != 3 || numbers.any((n) => n.isNegative)) return null;
      parts.add(
        SongClipPart(song: numbers[0], clip: numbers[1], length: numbers[2]),
      );
    }
    return SongClipMap(parts);
  }

  /// In the song's order.
  final List<SongClipPart> parts;

  List<List<int>> toJson() => [
    for (final part in parts)
      [
        part.song.inMilliseconds,
        part.clip.inMilliseconds,
        part.length.inMilliseconds,
      ],
  ];

  /// The clip's moment for [position] of the song; null where the clip has
  /// nothing of it.
  Duration? at(Duration position) {
    for (final part in parts) {
      if (position < part.song) return null;
      if (position < part.end) return part.clip + position - part.song;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is SongClipMap && listEquals(other.parts, parts);

  @override
  int get hashCode => Object.hashAll(parts);
}
