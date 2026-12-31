import 'dart:async';

import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyConnect');

/// How loud a speaker is, and its silence during advertisements.
class SpeakerVolume {
  SpeakerVolume({
    required Future<void> Function(double level) send,
    required DateTime Function() now,
  }) : _send = send,
       _now = now;

  /// How long a speaker may still tell the level from before.
  static const _settles = Duration(milliseconds: 1500);

  /// No advertisement is that long: something keeps the speaker silent.
  static const silentAtMost = Duration(seconds: 90);

  final Future<void> Function(double level) _send;
  final DateTime Function() _now;

  double? _level;
  DateTime _held = DateTime(0);
  double? _wanted;
  bool _going = false;

  bool _silent = false;
  bool _staysLoud = false;
  Timer? _limit;
  Future<void> Function(bool on)? _hush;

  /// From 0 to 1; null for a speaker whose volume cannot be set from here.
  double? get level => _level;
  bool get silent => _silent;

  /// Follows another speaker, which is at [level]. One with a way of its own
  /// to be silent brings it as [hush].
  void begin(double? level, {Future<void> Function(bool on)? hush}) {
    end();
    _level = level;
    _hush = hush;
    _held = DateTime(0);
    _staysLoud = false;
  }

  /// Lets go of the speaker. Answers with the level it has to get back.
  double? end() {
    final owed = _silent && _hush == null ? _level : null;
    _silent = false;
    _limit?.cancel();
    _wanted = null;
    _hush = null;
    return owed;
  }

  /// The speaker says how loud it is.
  void hear(double? level) {
    if (!_silent && _hush == null && _now().isAfter(_held)) _level = level;
  }

  void set(double level) {
    if (_level == null) return;
    _level = level;
    // After an advertisement it is as loud as was asked for meanwhile.
    if (!_silent) give(level);
  }

  /// Nobody hears an advertisement: the speaker is silent while [on].
  void silence(bool on) {
    if (on == _silent || on && _staysLoud) return;
    _silent = on;
    _limit?.cancel();
    if (on) {
      _limit = Timer(silentAtMost, () {
        silence(false);
        _staysLoud = true;
      });
    }
    if (_hush case final hush?) {
      unawaited(
        hush(on).catchError((Object error) {
          _log.w('An advertisement was not silenced: $error');
        }),
      );
    } else if (_level case final level?) {
      give(on ? 0 : level);
    }
  }

  /// Sends one level after the other, and of many only the last.
  void give(double level) {
    _held = _now().add(_settles);
    _wanted = level;
    if (!_going) unawaited(_sendAll());
  }

  Future<void> _sendAll() async {
    _going = true;
    try {
      while (_wanted != null) {
        final wanted = _wanted!;
        _wanted = null;
        await _send(wanted);
      }
    } on Object catch (error) {
      _log.w('The speaker did not take the volume: $error');
      _held = DateTime(0);
    } finally {
      _going = false;
    }
  }
}
