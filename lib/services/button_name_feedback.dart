import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/utils/android_tv.dart';

/// The click and the vibration as a button that is held shows its name.
///
/// Flutter's tooltip has one switch for both, and buttons build their tooltip
/// themselves. So both go out as always and [ButtonNameMessenger] takes out
/// the one that is turned off here. Other holds and vibrations keep theirs.
abstract final class ButtonNameFeedback {
  static bool sound = true;
  static bool vibration = true;

  static void follow(AppSettings settings) {
    sound = settings.buttonNameSound;
    vibration = settings.buttonNameVibration;
  }

  /// Only iOS clicks; Android answers a hold with a vibration alone.
  static bool get hasSound => defaultTargetPlatform == TargetPlatform.iOS;

  static bool get hasVibration =>
      hasSound ||
      defaultTargetPlatform == TargetPlatform.android && !isAndroidTv;
}

/// The binding on phones and tablets, with [ButtonNameMessenger] in place.
class ButtonNameBinding extends WidgetsFlutterBinding {
  static ButtonNameBinding? _instance;

  static WidgetsBinding ensureInitialized() =>
      _instance ??= ButtonNameBinding();

  @override
  BinaryMessenger createBinaryMessenger() =>
      ButtonNameMessenger(super.createBinaryMessenger());
}

/// Holds back a click or vibration that is turned off until the current step
/// of code is over. A tooltip announces its name in the step that asked for
/// them, and then they are dropped. Without a name they go out after all.
class ButtonNameMessenger extends BinaryMessenger {
  ButtonNameMessenger(this._inner);

  static const _platform = JSONMethodCodec();

  /// Both messages are far shorter, a copied text may be far longer.
  static const _longest = 160;

  final BinaryMessenger _inner;
  final _held = <({ByteData message, Completer<ByteData?> answer})>[];

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    if (message != null) {
      if (channel == SystemChannels.platform.name && _turnedOff(message)) {
        return _hold(message);
      }
      if (_held.isNotEmpty &&
          channel == SystemChannels.accessibility.name &&
          _showsName(message)) {
        _drop();
      }
    }
    return _inner.send(channel, message);
  }

  static bool _turnedOff(ByteData message) {
    if (ButtonNameFeedback.sound && ButtonNameFeedback.vibration) return false;
    if (message.lengthInBytes > _longest) return false;
    final call = _platform.decodeMethodCall(message);
    return switch ((call.method, call.arguments)) {
      ('SystemSound.play', 'SystemSoundType.click') =>
        !ButtonNameFeedback.sound,
      // Android's hold names no type, iOS asks for a heavy one.
      ('HapticFeedback.vibrate', null || 'HapticFeedbackType.heavyImpact') =>
        !ButtonNameFeedback.vibration,
      _ => false,
    };
  }

  static bool _showsName(ByteData message) =>
      switch (SystemChannels.accessibility.codec.decodeMessage(message)) {
        {'type': 'tooltip'} => true,
        _ => false,
      };

  Future<ByteData?> _hold(ByteData message) {
    final answer = Completer<ByteData?>();
    if (_held.isEmpty) scheduleMicrotask(_release);
    _held.add((message: message, answer: answer));
    return answer.future;
  }

  void _drop() {
    for (final held in _held) {
      held.answer.complete(_platform.encodeSuccessEnvelope(null));
    }
    _held.clear();
  }

  void _release() {
    final held = [..._held];
    _held.clear();
    for (final (:message, :answer) in held) {
      answer.complete(_inner.send(SystemChannels.platform.name, message));
    }
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      _inner.setMessageHandler(channel, handler);

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) =>
      // The interface still asks for it.
      // ignore: deprecated_member_use
      _inner.handlePlatformMessage(channel, data, callback);
}
