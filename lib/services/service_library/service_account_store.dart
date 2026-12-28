import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/services/scrobbling/scrobble_store.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Someone signed in at a service: the name to show and what signs the
/// requests.
typedef ServiceAccount = ({String user, Map<String, dynamic> session});

/// Keeps the sign-ins in OS secure storage and what was read from each
/// service in a file of its own.
class ServiceAccountStore {
  const ServiceAccountStore({
    this.storage = scrobbleSecureStorage,
    this.directory = getApplicationSupportDirectory,
  });

  final FlutterSecureStorage storage;
  final Future<Directory> Function() directory;

  static String _key(LibraryService service) =>
      'service_library_${service.name}_v1';

  static const _spotifyAppKey = 'service_library_spotify_app_v1';
  static const _pendingKey = 'service_library_sign_in_v1';

  Future<ServiceAccount?> readAccount(LibraryService service) async {
    final json = await _readMap(_key(service));
    final user = json?['user'], session = json?['session'];
    if (user is! String || session is! Map<String, dynamic>) return null;
    return (user: user, session: session);
  }

  Future<void> writeAccount(LibraryService service, ServiceAccount? account) =>
      account == null
      ? storage.delete(key: _key(service))
      : storage.write(
          key: _key(service),
          value: jsonEncode({'user': account.user, 'session': account.session}),
        );

  /// The id of the app a person made at Spotify, kept for the next sign-in.
  Future<String?> readSpotifyApp() => storage.read(key: _spotifyAppKey);

  Future<void> writeSpotifyApp(String clientId) =>
      storage.write(key: _spotifyAppKey, value: clientId);

  /// A sign-in under way in the browser, which outlives the app.
  Future<Map<String, dynamic>?> readPending() => _readMap(_pendingKey);

  Future<void> writePending(Map<String, String>? pending) => pending == null
      ? storage.delete(key: _pendingKey)
      : storage.write(key: _pendingKey, value: jsonEncode(pending));

  Future<Map<String, dynamic>?> _readMap(String key) async {
    final raw = await storage.read(key: key);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }

  Future<File> _file(LibraryService service) async => File(
    p.join(
      (await directory()).path,
      'service_library',
      '${service.scheme}.json',
    ),
  );

  Future<ServiceLibrary> readLibrary(LibraryService service) async {
    final file = await _file(service);
    if (!await file.exists()) return ServiceLibrary.empty;
    try {
      return await compute(_decode, await file.readAsString());
    } on Object {
      // Everything in it can be read from the service again.
      return ServiceLibrary.empty;
    }
  }

  Future<void> writeLibrary(
    LibraryService service,
    ServiceLibrary library,
  ) async {
    final file = await _file(service);
    await file.parent.create(recursive: true);
    // A write that breaks off leaves the old file whole.
    final next = File('${file.path}.new');
    await next.writeAsString(await compute(_encode, library), flush: true);
    await next.rename(file.path);
  }

  Future<void> deleteLibrary(LibraryService service) async {
    final file = await _file(service);
    if (await file.exists()) await file.delete();
  }
}

ServiceLibrary _decode(String text) {
  final json = jsonDecode(text);
  return json is Map<String, dynamic>
      ? ServiceLibrary.fromJson(json)
      : ServiceLibrary.empty;
}

String _encode(ServiceLibrary library) => jsonEncode(library.toJson());
