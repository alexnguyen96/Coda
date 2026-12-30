import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/lock_player_feed.dart';
import 'package:mornye/utils/logger.dart';

/// The playing song in a small window over the other apps. Android moves the
/// app into it, picture in picture, when it is left while a song plays;
/// `SongPictureInPictureHost` then draws the song instead of the page.
class SongPictureInPicture {
  SongPictureInPicture({
    MethodChannel channel = const OptionalMethodChannel(
      'com.zarz.mornye/picture_in_picture',
    ),
    LockPlayerFeed? feed,
    bool? android,
  }) : _channel = channel,
       feed = feed ?? LockPlayerFeed(),
       _android = android ?? defaultTargetPlatform == TargetPlatform.android;

  static final instance = SongPictureInPicture();
  static final _log = AppLogger('PictureInPicture');

  final MethodChannel _channel;
  final bool _android;

  /// The song and its lines, followed only while the window shows.
  final LockPlayerFeed feed;

  /// Whether the app is in the small window now.
  final shown = ValueNotifier(false);

  AudioHandler? _handler;
  StreamSubscription<bool>? _playing;
  bool _on = false;
  bool _wanted = false;

  /// Whether this device has such windows. A television does not, nor does
  /// Android 7.
  Future<bool> supported() async =>
      _android && await _ask<bool>('supported') != false;

  void configure(AppSettings settings) {
    feed.preference = settings.lockScreenLyricsPreference;
    final on =
        _android && settings.pictureInPicture && settings.usesBuiltInPlayer;
    if (on == _on) return;
    _on = on;
    if (on) _channel.setMethodCallHandler(_called);
    _follow();
  }

  void bind(AudioHandler handler) {
    if (identical(_handler, handler)) return;
    _handler = handler;
    feed.bind(handler);
    _follow();
  }

  /// Offers the window while something plays: an app left in silence just
  /// closes.
  void _follow() {
    unawaited(_playing?.cancel());
    _playing = null;
    final handler = _handler;
    if (!_on || handler == null) {
      _want(false);
      return;
    }
    _playing = handler.playbackState
        .map((state) => state.playing)
        .distinct()
        .listen(_want);
  }

  void _want(bool wanted) {
    if (wanted == _wanted) return;
    _wanted = wanted;
    unawaited(_ask<void>('want', wanted));
  }

  Future<void> _called(MethodCall call) async {
    if (call.method != 'shown') return;
    final now = call.arguments == true;
    feed.active = now;
    shown.value = now;
  }

  Future<T?> _ask<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      _log.w('$method failed: ${error.code}');
      return null;
    }
  }
}
