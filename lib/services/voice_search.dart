import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum VoiceSearchError {
  /// The microphone or the speech recognition is not allowed.
  permission,

  /// The device has no speech recognition.
  unavailable,
  failed,
}

class VoiceSearchException implements Exception {
  const VoiceSearchException(this.error);

  final VoiceSearchError error;

  @override
  String toString() => 'VoiceSearchException(${error.name})';
}

/// Turns what the person says into words, with the speech recognition of the
/// phone. Android listens in a window of its own; on iPhone the app shows a
/// page meanwhile ([showsPage]).
class VoiceSearch {
  const VoiceSearch([
    this._channel = const MethodChannel('com.zarz.mornye/voice_search'),
  ]);

  final MethodChannel _channel;

  /// Whether this app has to show that it listens.
  bool get showsPage => defaultTargetPlatform == TargetPlatform.iOS;

  /// The words that were said, or null when there were none or the person
  /// closed the window. [prompt] says what to say, in Android's window.
  /// [onHeard] gets the words so far on iPhone. Throws
  /// [VoiceSearchException].
  Future<String?> listen({
    required String prompt,
    ValueChanged<String>? onHeard,
  }) async {
    if (onHeard != null) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'heard' && call.arguments is String) {
          onHeard(call.arguments as String);
        }
      });
    }
    try {
      final words = await _channel.invokeMethod<String>('listen', {
        'prompt': prompt,
      });
      return words == null || words.trim().isEmpty ? null : words.trim();
    } on PlatformException catch (error) {
      throw VoiceSearchException(switch (error.code) {
        'permission' => VoiceSearchError.permission,
        'unavailable' => VoiceSearchError.unavailable,
        _ => VoiceSearchError.failed,
      });
    } on MissingPluginException {
      throw const VoiceSearchException(VoiceSearchError.unavailable);
    } finally {
      if (onHeard != null) _channel.setMethodCallHandler(null);
    }
  }

  /// iPhone: ends listening; [listen] answers with the words so far.
  Future<void> stop() => _end('stop');

  /// iPhone: ends listening; [listen] answers with nothing.
  Future<void> cancel() => _end('cancel');

  Future<void> _end(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on PlatformException {
      // It had ended already.
    } on MissingPluginException {
      // It never listened.
    }
  }
}

final voiceSearchProvider = Provider<VoiceSearch>((_) => const VoiceSearch());
