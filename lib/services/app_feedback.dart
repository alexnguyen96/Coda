import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/utils/android_tv.dart';

/// The clicks and small vibrations that answer a touch, each on or off for
/// the whole app. Vibrating along with the music is a setting of its own and
/// takes another way to the phone.
abstract final class AppFeedback {
  static bool sounds = true;
  static bool haptics = true;

  static void follow(AppSettings settings) {
    sounds = settings.feedbackSounds;
    haptics = settings.feedbackHaptics;
  }

  /// Android clicks on a tap, iOS on a hold.
  static bool get hasSounds =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  static bool get hasHaptics => hasSounds && !isAndroidTv;
}

/// The binding on phones and tablets, with [AppFeedbackMessenger] in place.
class AppFeedbackBinding extends WidgetsFlutterBinding {
  static AppFeedbackBinding? _instance;

  static WidgetsBinding ensureInitialized() =>
      _instance ??= AppFeedbackBinding();

  @override
  BinaryMessenger createBinaryMessenger() =>
      AppFeedbackMessenger(super.createBinaryMessenger());
}

/// Keeps the sounds and vibrations that are turned off from the phone.
///
/// Every one of them passes here: the app's own, and those that Flutter's
/// buttons, rows, pickers and text fields ask for by themselves.
class AppFeedbackMessenger extends BinaryMessenger {
  AppFeedbackMessenger(this._inner);

  static const _codec = JSONMethodCodec();

  /// Their messages are far shorter; a copied text may be far longer.
  static const _longest = 160;

  final BinaryMessenger _inner;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) =>
      message != null &&
          channel == SystemChannels.platform.name &&
          _turnedOff(message)
      ? Future.value(_codec.encodeSuccessEnvelope(null))
      : _inner.send(channel, message);

  static bool _turnedOff(ByteData message) {
    if (AppFeedback.sounds && AppFeedback.haptics) return false;
    if (message.lengthInBytes > _longest) return false;
    return switch (_codec.decodeMethodCall(message).method) {
      'SystemSound.play' => !AppFeedback.sounds,
      'HapticFeedback.vibrate' => !AppFeedback.haptics,
      _ => false,
    };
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
