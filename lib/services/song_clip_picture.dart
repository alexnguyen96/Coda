import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/song_clips.dart';
import 'package:video_player/video_player.dart';

/// The picture of a clip, as the player that shows it.
abstract interface class ClipPicture {
  /// Reads the clip; throws when it cannot be shown.
  Future<void> open();
  Future<Duration?> position();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> dispose();

  bool get playing;

  /// Whether it stands still because its host is slow.
  bool get waiting;

  /// Whether it broke off.
  ValueListenable<bool> get failed;
  double get aspectRatio;

  /// The picture itself, which may be in several places at once.
  Widget get view;
}

/// Plays the clip without its sound, beside the song.
class VideoClipPicture implements ClipPicture {
  VideoClipPicture(OpenSongClip clip)
    : _controller = VideoPlayerController.networkUrl(
        clip.address,
        formatHint: clip.clip.picture.isHls ? VideoFormat.hls : null,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );

  final VideoPlayerController _controller;

  final _failed = ValueNotifier(false);

  @override
  ValueListenable<bool> get failed => _failed;

  @override
  Future<void> open() async {
    try {
      await _controller.initialize();
      await _controller.setVolume(0);
      _controller.addListener(_watch);
    } finally {
      await restoreMusicAudioSessionAfterVideo();
    }
  }

  void _watch() => _failed.value = _controller.value.hasError;

  @override
  Future<Duration?> position() => _controller.position;

  @override
  Future<void> play() => _controller.play();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seek(Duration position) => _controller.seekTo(position);

  @override
  Future<void> setSpeed(double speed) => _controller.setPlaybackSpeed(speed);

  @override
  bool get playing => _controller.value.isPlaying;

  @override
  bool get waiting => _controller.value.isBuffering;

  @override
  double get aspectRatio => _controller.value.aspectRatio;

  @override
  late final Widget view = VideoPlayer(_controller);

  @override
  Future<void> dispose() {
    _controller.removeListener(_watch);
    return _controller.dispose();
  }
}
