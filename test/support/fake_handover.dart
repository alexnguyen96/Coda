import 'dart:io';
import 'dart:typed_data';

import 'package:mornye/services/handover/handover_seal.dart';

/// Writes the key and the token in front of the file in place of sealing it.
class FakeHandoverSeal implements HandoverSeal {
  static final _key = Uint8List.fromList(List.filled(32, 7));

  @override
  Future<({Uint8List private, Uint8List public})> keys() async =>
      (private: _key, public: _key);

  @override
  Future<void> seal({
    required Uint8List public,
    required Uint8List token,
    required String input,
    required String output,
  }) async => File(
    output,
  ).writeAsBytes([...public, ...token, ...await File(input).readAsBytes()]);

  @override
  Future<void> open({
    required Uint8List private,
    required Uint8List token,
    required String input,
    required String output,
  }) async {
    final bytes = await File(input).readAsBytes();
    final head = [...private, ...token];
    for (var i = 0; i < head.length; i++) {
      if (bytes[i] != head[i]) throw const FormatException('Not for this one');
    }
    await File(output).writeAsBytes(bytes.sublist(head.length));
  }
}
