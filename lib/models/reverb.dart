import 'package:flutter/foundation.dart';

/// The rooms a song can play in. [custom] is the listener's own.
enum ReverbPreset { off, room, hall, custom }

/// A room around the song: how much of it is heard, how large it is and how
/// soft its walls are, each from 0 to 1.
@immutable
class ReverbRoom {
  const ReverbRoom({
    required this.mix,
    required this.size,
    required this.damping,
  });

  static const small = ReverbRoom(mix: 0.25, size: 0.35, damping: 0.6);
  static const hall = ReverbRoom(mix: 0.35, size: 0.85, damping: 0.3);

  final double mix;
  final double size;
  final double damping;

  /// What both phones' `setReverb` reads. Null [room] turns it off.
  static Map<String, Object> toNative(ReverbRoom? room) => {
    'enabled': room != null,
    if (room != null) ...{
      'mix': room.mix,
      'size': room.size,
      'damping': room.damping,
    },
  };

  @override
  bool operator ==(Object other) =>
      other is ReverbRoom &&
      other.mix == mix &&
      other.size == size &&
      other.damping == damping;

  @override
  int get hashCode => Object.hash(mix, size, damping);
}

/// The speed "Slowed + Reverb" plays at, its pitch falling with it.
const slowedReverbSpeed = 0.85;
