import 'dart:convert';

import 'package:flutter/services.dart';

/// Seals a file for the phone that showed the code. The work is done in the
/// Rust backend; tests fake it.
abstract interface class HandoverSeal {
  /// A pair of keys for one transfer.
  Future<({Uint8List private, Uint8List public})> keys();

  /// Writes [input] sealed for [public] to [output].
  Future<void> seal({
    required Uint8List public,
    required Uint8List token,
    required String input,
    required String output,
  });

  /// The reverse. Throws when [input] was not sealed for this key and token.
  Future<void> open({
    required Uint8List private,
    required Uint8List token,
    required String input,
    required String output,
  });
}

/// [HandoverSeal] over the phone's Link channel, whose arguments and replies
/// are JSON text.
class ChannelHandoverSeal implements HandoverSeal {
  const ChannelHandoverSeal([
    this._channel = const MethodChannel('com.zarz.mornye/link'),
  ]);

  final MethodChannel _channel;

  @override
  Future<({Uint8List private, Uint8List public})> keys() async {
    final reply = await _channel.invokeMethod<String>('linkHandoverKeys', '{}');
    final json = jsonDecode(reply ?? '');
    if (json case {
      'private': final String private,
      'public': final String public,
    }) {
      return (private: _decode(private), public: _decode(public));
    }
    throw const FormatException('The reply has no keys');
  }

  @override
  Future<void> seal({
    required Uint8List public,
    required Uint8List token,
    required String input,
    required String output,
  }) => _channel.invokeMethod<String>(
    'linkHandoverSeal',
    jsonEncode({
      'public': _encode(public),
      'token': _encode(token),
      'input': input,
      'output': output,
    }),
  );

  @override
  Future<void> open({
    required Uint8List private,
    required Uint8List token,
    required String input,
    required String output,
  }) => _channel.invokeMethod<String>(
    'linkHandoverOpen',
    jsonEncode({
      'private': _encode(private),
      'token': _encode(token),
      'input': input,
      'output': output,
    }),
  );

  static String _encode(Uint8List bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _decode(String text) =>
      base64Url.decode(base64Url.normalize(text));
}
