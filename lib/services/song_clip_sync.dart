import 'package:flutter/foundation.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/services/song_clip_picture.dart';

/// Where the song is, at the moment it was read.
typedef SongMoment = ({Duration position, bool playing, double speed});

/// Keeps the picture of a clip with the song. The song leads: the picture
/// jumps when it is far off and runs a little faster or slower when it is
/// nearly right, which nobody sees.
class SongClipSync {
  SongClipSync({required this.map, required this.picture});

  final SongClipMap map;
  final ClipPicture picture;

  /// Eyes do not notice a picture this far from the sound.
  static const _right = Duration(milliseconds: 40);
  static const _far = Duration(milliseconds: 450);

  /// A paused picture has no speed to catch up with.
  static const _farPaused = Duration(milliseconds: 120);
  static const _slowest = .88;
  static const _fastest = 1.12;

  /// Whether the clip has a picture for this moment of the song.
  final shown = ValueNotifier(false);

  /// How long a jump takes until the picture runs again.
  Duration _jump = const Duration(milliseconds: 150);
  bool _jumped = false;
  double _speed = 1;
  bool _busy = false;
  bool _ended = false;

  /// Compares the picture with the song once. [read] tells where that is, as
  /// it goes on while the picture is asked.
  Future<void> follow(SongMoment Function() read) async {
    if (_busy || _ended) return;
    _busy = true;
    try {
      await _follow(read);
    } finally {
      _busy = false;
    }
  }

  Future<void> _follow(SongMoment Function() read) async {
    if (map.at(read().position) == null) {
      shown.value = false;
      if (picture.playing) await picture.pause();
      return;
    }
    // Another jump would only make its host start over.
    if (picture.waiting && shown.value) return;
    final at = await picture.position();
    if (_ended) return;
    final song = read();
    final wanted = map.at(song.position);
    if (at == null || wanted == null) return;
    final behind = wanted - at;
    final far = song.playing ? _far : _farPaused;
    if (behind.abs() > far || !shown.value && behind.abs() > _right) {
      await picture.seek(song.playing ? wanted + _jump * song.speed : wanted);
      _jumped = song.playing;
    } else if (_jumped) {
      // The first look after a jump shows how long it took.
      _jumped = false;
      final took = _jump + behind;
      _jump = took < Duration.zero
          ? Duration.zero
          : took > const Duration(seconds: 1)
          ? const Duration(seconds: 1)
          : took;
    }
    if (_ended) return;
    final off = _jumped || behind.abs() <= _right
        ? 1.0
        : (1 + behind.inMilliseconds / 2500).clamp(_slowest, _fastest);
    final speed = song.speed * off;
    if ((speed - _speed).abs() > .005) {
      _speed = speed;
      await picture.setSpeed(speed);
    }
    if (_ended) return;
    if (song.playing != picture.playing) {
      await (song.playing ? picture.play() : picture.pause());
    }
    if (!_ended) shown.value = true;
  }

  /// Leaves the picture as it is.
  void end() {
    _ended = true;
    shown.value = false;
  }
}
