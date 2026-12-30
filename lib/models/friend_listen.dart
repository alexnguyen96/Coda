import 'package:flutter/foundation.dart';
import 'package:mornye/models/track.dart';

/// What somebody the listener follows played last.
@immutable
class FriendListen {
  const FriendListen({
    required this.id,
    required this.name,
    required this.song,
    required this.at,
    this.picture,
    this.from = '',
  });

  /// The person, as the service names them.
  final String id;
  final String name;
  final String? picture;
  final Track song;

  /// The playlist, album or artist it played from.
  final String from;

  /// When the song began.
  final DateTime at;

  /// Songs rarely last longer, and the service tells only when one begins.
  static const _playing = Duration(minutes: 15);

  bool isPlaying(DateTime now) {
    final since = now.difference(at);
    return since >= -const Duration(minutes: 5) && since < _playing;
  }

  @override
  bool operator ==(Object other) =>
      other is FriendListen &&
      other.id == id &&
      other.name == name &&
      other.picture == picture &&
      other.song.id == song.id &&
      other.from == from &&
      other.at == at;

  @override
  int get hashCode => Object.hash(id, name, picture, song.id, from, at);
}
