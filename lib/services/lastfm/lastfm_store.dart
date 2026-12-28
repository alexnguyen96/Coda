import 'dart:convert';

import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/lastfm/lastfm_key_store.dart';
import 'package:mornye/services/scrobbling/scrobble_store.dart';

/// A token waiting for approval in the browser. It is kept so a phone that
/// ends the app while the browser is open can still finish connecting.
typedef LastfmAuthorization = ({String token, DateTime created});

abstract class LastfmStore implements ScrobbleStore<LastfmSession> {
  Future<LastfmAuthorization?> readAuthorization();
  Future<void> writeAuthorization(LastfmAuthorization? authorization);
}

/// [prefix] names the service.
///
/// Coda signs in to Last.fm for itself. Two apps that one person signs on an
/// iPhone can read each other's keychain, and Mornye's session is of no use
/// here: Last.fm only takes it with the key it was made with.
class LocalLastfmStore extends LocalScrobbleStore<LastfmSession>
    implements LastfmStore {
  LocalLastfmStore({String prefix = 'lastfm', super.preferences, super.storage})
    : _authorizationKey = '${_own(prefix)}_authorization_v1',
      _earlierSessionKey = prefix == 'lastfm' ? 'lastfm_session_v1' : null,
      super(
        sessionKey: '${_own(prefix)}_session_v1',
        stateKey: '${prefix}_scrobbles_v1',
        decode: LastfmSession.fromJson,
        encode: (session) => session.toJson(),
      );

  static String _own(String prefix) =>
      prefix == 'lastfm' ? 'coda_lastfm' : prefix;

  final String _authorizationKey;

  /// Where Coda kept its session before it had a name of its own for it, the
  /// one that Mornye uses.
  final String? _earlierSessionKey;

  @override
  Future<LastfmSession?> readSession() async {
    var raw = await storage.read(key: sessionKey);
    if (raw == null) {
      final earlier = _earlierSessionKey;
      if (earlier == null) return null;
      // Coda could connect only through a person's own API account, so
      // without one the session is Mornye's.
      final keys = await LastfmKeyStore(storage: storage).read();
      raw = keys == null ? '' : await storage.read(key: earlier) ?? '';
      // An empty one says that this was looked into.
      await storage.write(key: sessionKey, value: raw);
    }
    if (raw.isEmpty) return null;
    return LastfmSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Future<void> writeSession(LastfmSession? session) =>
      session == null && _earlierSessionKey != null
      ? storage.write(key: sessionKey, value: '')
      : super.writeSession(session);

  @override
  Future<LastfmAuthorization?> readAuthorization() async {
    final raw = await storage.read(key: _authorizationKey);
    if (raw == null) return null;
    final json = jsonDecode(raw);
    if (json is! Map) return null;
    final token = json['token'], created = json['created'];
    if (token is! String || token.isEmpty || created is! int) return null;
    return (
      token: token,
      created: DateTime.fromMillisecondsSinceEpoch(created, isUtc: true),
    );
  }

  @override
  Future<void> writeAuthorization(LastfmAuthorization? authorization) async {
    if (authorization == null) {
      await storage.delete(key: _authorizationKey);
    } else {
      await storage.write(
        key: _authorizationKey,
        value: jsonEncode({
          'token': authorization.token,
          'created': authorization.created.millisecondsSinceEpoch,
        }),
      );
    }
  }
}
