import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mornye/services/secure_storage_options.dart';

/// What opens an AirPlay receiver that lets not everybody in: the pairing
/// made with the code it showed, or its password.
typedef CastAccess = ({String? pairing, String? password});

/// Keeps a [CastAccess] for each receiver in OS secure storage.
class CastAccessStore {
  const CastAccessStore({
    this.storage = const FlutterSecureStorage(
      aOptions: secureStorageAndroidOptions,
      mOptions: secureStorageMacOsOptions,
    ),
  });

  final FlutterSecureStorage storage;

  static const _key = 'cast_access_v1';
  static const CastAccess none = (pairing: null, password: null);

  Future<Map<String, dynamic>> _all() async {
    try {
      final all = jsonDecode(await storage.read(key: _key) ?? '{}');
      return all is Map<String, dynamic> ? all : {};
    } on FormatException {
      return {};
    }
  }

  Future<CastAccess> read(String deviceId) async {
    final kept = (await _all())[deviceId];
    if (kept is! Map) return none;
    final pairing = kept['pairing'], password = kept['password'];
    return (
      pairing: pairing is String ? pairing : null,
      password: password is String ? password : null,
    );
  }

  Future<void> write(String deviceId, CastAccess access) async {
    final all = await _all();
    all[deviceId] = {'pairing': ?access.pairing, 'password': ?access.password};
    await storage.write(key: _key, value: jsonEncode(all));
  }
}
