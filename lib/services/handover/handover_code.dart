import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:mornye/services/link/client/link_client_session.dart';

/// What the phone that receives shows as a QR code: the key everything is
/// sealed for, a one-time token and where on the local network it waits.
class HandoverCode {
  HandoverCode({
    required this.publicKey,
    required this.token,
    required this.port,
    required this.hosts,
  }) : assert(publicKey.length == _keyBytes && token.length == _keyBytes);

  static const _head = 'CODAMOVE1';
  static const _keyBytes = 32;
  static const maxHosts = 4;

  final Uint8List publicKey;
  final Uint8List token;
  final int port;

  /// IPv4 addresses, the likeliest first.
  final List<String> hosts;

  /// Only characters a QR code packs densely: capitals, digits and `/+.`.
  String get text =>
      [_head, _hex(publicKey), _hex(token), '$port', hosts.join('+')].join('/');

  /// Where the receiver answers. The token itself never goes over the network
  /// in the clear.
  String get path =>
      '/coda-move/${_hex(Uint8List.fromList(sha256.convert(token).bytes)).substring(0, 32).toLowerCase()}';

  Uri at(String host) =>
      Uri(scheme: 'http', host: host, port: port, path: path);

  /// The code in [text], or null when it is another kind of code. An address
  /// outside the local network is no place to send a person's accounts to.
  static HandoverCode? parse(String text) {
    final parts = text.trim().split('/');
    if (parts.length != 5 || parts[0] != _head) return null;
    final publicKey = _bytes(parts[1]), token = _bytes(parts[2]);
    final port = int.tryParse(parts[3]);
    final hosts = parts[4].split('+');
    if (publicKey == null ||
        token == null ||
        port == null ||
        port < 1 ||
        port > 65535 ||
        hosts.length > maxHosts ||
        !hosts.every(isLocalHost)) {
      return null;
    }
    return HandoverCode(
      publicKey: publicKey,
      token: token,
      port: port,
      hosts: hosts,
    );
  }

  static bool isLocalHost(String host) {
    final address = InternetAddress.tryParse(host);
    return address != null &&
        address.type == InternetAddressType.IPv4 &&
        linkLanIpAddress(address);
  }

  static String _hex(Uint8List bytes) => [
    for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
  ].join().toUpperCase();

  static Uint8List? _bytes(String hex) {
    if (!RegExp('^[0-9A-F]{${_keyBytes * 2}}\$').hasMatch(hex)) return null;
    return Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }
}
