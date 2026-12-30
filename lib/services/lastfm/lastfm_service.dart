import 'dart:async';

import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState;
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/lastfm/lastfm_key_store.dart';
import 'package:mornye/services/lastfm/lastfm_store.dart';
import 'package:mornye/services/scrobbling/scrobble_listening.dart';
import 'package:mornye/services/scrobbling/scrobble_store.dart';
import 'package:mornye/services/scrobbling/scrobbler.dart';
import 'package:url_launcher/url_launcher.dart';

/// Scrobbles to a Last.fm-compatible server, Last.fm itself or Libre.fm,
/// signed in through the server's approval page in the browser.
class LastfmService extends Scrobbler<LastfmSession> {
  LastfmService({
    LastfmApi? api,
    LastfmStore? store,
    LastfmKeyStore? keys,
    DateTime Function()? now,
    Duration Function()? elapsed,
    Future<bool> Function(Uri)? openBrowser,
  }) : this._(
         api ?? LastfmApi(),
         store ?? LocalLastfmStore(),
         // A service with a store of its own says where its keys are.
         keys ?? (store == null ? const LastfmKeyStore() : null),
         openBrowser ?? _launch,
         now,
         elapsed,
       );

  LastfmService._(
    this._api,
    LastfmStore store,
    this._keys,
    this._openBrowser,
    DateTime Function()? now,
    Duration Function()? elapsed,
  ) : _authorizations = store,
      super(store: store, now: now, elapsed: elapsed);

  /// Libre.fm, with its own account, switches and queue.
  factory LastfmService.librefm() => LastfmService(
    api: LastfmApi(server: LastfmServer.librefm),
    store: LocalLastfmStore(prefix: 'librefm'),
  );

  static Future<bool> _launch(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  final LastfmApi _api;
  final LastfmStore _authorizations;
  final LastfmKeyStore? _keys;
  bool _ownKeys = false;
  final Future<bool> Function(Uri) _openBrowser;
  String? _token;
  DateTime? _tokenCreated;
  LastfmAuthorization? _restoring;
  AppLifecycleListener? _lifecycle;
  bool _away = false;
  static const _tokenLifetime = Duration(hours: 1);

  @override
  bool get configured => _api.credentials.configured;
  bool get awaitingAuthorization => _token != null;

  /// Whether the person can enter an API account, and whether they have.
  bool get takesKeys => _keys != null;
  bool get ownKeys => _ownKeys;

  /// The key public reads go with, such as those that fill Home.
  String get apiKey => _api.credentials.apiKey;

  /// Connects through the person's own API account from now on, or through
  /// the build's again with null. An account signed in through the one before
  /// is signed out, since Last.fm ties the two together.
  Future<void> useKeys(LastfmCredentials? keys) async {
    final store = _keys;
    if (closed || store == null) return;
    await initialize();
    if (awaitingAuthorization) cancelConnection();
    if (connected) await disconnect();
    try {
      await store.write(keys);
    } on Object {
      problem = ScrobbleProblem.storage;
      notify();
      return;
    }
    _api.credentials = keys ?? _api.server.credentials;
    _ownKeys = keys != null;
    problem = null;
    notify();
  }

  /// The account for another phone of the same person, with the API account
  /// it is tied to; null when nobody is signed in.
  Future<Map<String, dynamic>?> exportAccount() async {
    final account = await exportSession((session) => session.toJson());
    if (account != null && _ownKeys) {
      account['keys'] = {
        'key': _api.credentials.apiKey,
        'secret': _api.credentials.apiSecret,
      };
    }
    return account;
  }

  /// Signs in with what [exportAccount] gave on another phone. Throws
  /// [FormatException] when it is something else.
  Future<void> importAccount(Map<String, dynamic> json) async {
    final session = LastfmSession.fromJson(_map(json['session']));
    if (json['keys'] case {
      'key': final String key,
      'secret': final String secret,
    } when takesKeys) {
      await useKeys(LastfmCredentials(apiKey: key, apiSecret: secret));
    }
    if (configured) await importSession(session, json);
  }

  static Map<String, dynamic> _map(Object? json) =>
      json is Map<String, dynamic> ? json : const {};

  @override
  Future<void> readPendingConnection() async {
    try {
      if (await _keys?.read() case final keys?) {
        _api.credentials = keys;
        _ownKeys = true;
      }
    } on Object {
      // Without them, only the build's own key is left to connect with.
    }
    try {
      _restoring = await _authorizations.readAuthorization();
    } catch (_) {
      // A lost request only means connecting again.
      _restoring = null;
    }
  }

  @override
  void didInitialize() {
    final authorization = _restoring;
    _restoring = null;
    if (authorization == null) return;
    // The app ended while the browser was open: pick the request up.
    _token = authorization.token;
    _tokenCreated = authorization.created;
    if (connected ||
        now().difference(authorization.created) >= _tokenLifetime) {
      _clearToken();
    } else {
      _watchReturn();
      unawaited(finishConnection());
    }
  }

  Future<void> beginConnection() async {
    await initialize();
    if (closed || busy || !initialized) return;
    if (!configured) {
      problem = ScrobbleProblem.unavailable;
      notify();
      return;
    }
    final generation = nextGeneration();
    busy = true;
    problem = null;
    notify();
    try {
      final token = await _api.requestToken();
      if (closed || generation != this.generation) return;
      final created = now();
      _token = token;
      _tokenCreated = created;
      try {
        // Saved before the browser opens: the app may not outlive it.
        await serialize(
          () => _authorizations.writeAuthorization((
            token: token,
            created: created,
          )),
        );
      } catch (_) {
        // Without it, connecting still finishes while the app stays open.
      }
      if (closed || generation != this.generation) return;
      _watchReturn();
      if (!await _openBrowser(_api.authorizationUrl(token))) {
        throw StateError('Could not open the approval page');
      }
    } catch (_) {
      if (!closed && generation == this.generation) {
        _clearToken();
        problem = ScrobbleProblem.connection;
      }
    } finally {
      if (generation == this.generation) busy = false;
      notify();
    }
  }

  Future<void> finishConnection() async {
    final token = _token;
    if (closed || busy || token == null) return;
    if (now().difference(_tokenCreated!) >= _tokenLifetime) {
      cancelConnection();
      problem = ScrobbleProblem.expired;
      notify();
      return;
    }
    final generation = this.generation;
    busy = true;
    problem = null;
    notify();
    var savingSession = false;
    try {
      final session = await _api.session(token);
      if (closed || generation != this.generation) return;
      savingSession = true;
      await adoptSession(session, generation);
    } on LastfmException catch (error) {
      if (!closed && generation == this.generation) {
        problem = error.code == 14
            ? ScrobbleProblem.pending
            : error.code == 15 || error.code == 4
            ? ScrobbleProblem.expired
            : ScrobbleProblem.connection;
        if (problem == ScrobbleProblem.expired) _clearToken();
      }
    } catch (_) {
      if (!closed && generation == this.generation) {
        problem = savingSession
            ? ScrobbleProblem.storage
            : ScrobbleProblem.connection;
      }
    } finally {
      if (generation == this.generation) busy = false;
      notify();
    }
  }

  void cancelConnection() {
    nextGeneration();
    _clearToken();
    busy = false;
    problem = null;
    notify();
  }

  /// Finishes connecting once the app comes back from the browser. Only a
  /// return from the background counts, not the notification shade or a
  /// dialog over the app.
  void _onLifecycle(AppLifecycleState state) {
    if (closed || _token == null) return;
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _away = true;
      case AppLifecycleState.resumed when _away:
        _away = false;
        unawaited(finishConnection());
      default:
        break;
    }
  }

  void _watchReturn() {
    _away = false;
    _lifecycle ??= AppLifecycleListener(onStateChange: _onLifecycle);
  }

  void _clearToken() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _away = false;
    if (_token == null) return;
    _token = null;
    _tokenCreated = null;
    unawaited(
      serialize(
        () => _authorizations.writeAuthorization(null),
      ).catchError((Object _) {}),
    );
  }

  @override
  void abandonConnection() => _clearToken();

  @override
  Future<void> sendNowPlaying(LastfmSession session, ScrobbleTrack track) =>
      _api.nowPlaying(session, track.lastfmParameters);

  @override
  Future<void> submit(LastfmSession session, List<QueuedScrobble> batch) =>
      _api.scrobble(session, batch.map((entry) => entry.parameters).toList());

  @override
  ScrobbleFailure classify(Object error) => switch (error) {
    LastfmException(code: 9) => ScrobbleFailure.reauthenticate,
    LastfmException(retryable: false, code: 10 || 13 || 26) =>
      ScrobbleFailure.unavailable,
    LastfmException(retryable: false) => ScrobbleFailure.rejected,
    _ => ScrobbleFailure.retry,
  };

  @override
  void closeClient() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _api.close();
  }
}
