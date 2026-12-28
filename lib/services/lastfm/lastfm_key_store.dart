import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/scrobbling/scrobble_store.dart';

/// Keeps the API account a person made at Last.fm in OS secure storage. A
/// build without a key of its own connects through it.
class LastfmKeyStore {
  const LastfmKeyStore({this.storage = scrobbleSecureStorage});

  static const _key = 'lastfm_api_account_v1';

  final FlutterSecureStorage storage;

  Future<LastfmCredentials?> read() async {
    final raw = await storage.read(key: _key);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final key = json['key'], secret = json['secret'];
      if (key is! String || secret is! String) return null;
      final keys = LastfmCredentials(apiKey: key, apiSecret: secret);
      return keys.configured ? keys : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> write(LastfmCredentials? keys) => keys == null
      ? storage.delete(key: _key)
      : storage.write(
          key: _key,
          value: jsonEncode({'key': keys.apiKey, 'secret': keys.apiSecret}),
        );
}
