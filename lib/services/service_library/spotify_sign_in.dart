import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:mornye/services/service_library/spotify_session.dart';

/// The way to a sign-in at Spotify and back, for an app without a secret of
/// its own (PKCE). The person's own app there has to allow [redirect].
class SpotifySignIn {
  const SpotifySignIn({
    required this.clientId,
    required this.redirect,
    required this.state,
    required this.verifier,
  });

  factory SpotifySignIn.start({
    required String clientId,
    required String redirect,
  }) => SpotifySignIn(
    clientId: clientId,
    redirect: redirect,
    state: _random(24),
    verifier: _random(64),
  );

  static SpotifySignIn? fromJson(Map<String, dynamic>? json) => switch (json) {
    {
      'clientId': final String clientId,
      'redirect': final String redirect,
      'state': final String state,
      'verifier': final String verifier,
    } =>
      SpotifySignIn(
        clientId: clientId,
        redirect: redirect,
        state: state,
        verifier: verifier,
      ),
    _ => null,
  };

  /// Opens the app on a phone or a tablet.
  static const appScheme = 'coda-music';
  static const phoneRedirect = '$appScheme://spotify';

  /// Reaches the app on a computer.
  static const computerRedirect = 'http://127.0.0.1:43879/spotify';

  /// Where the sign-in of Spotify's own app comes back to, on any device: a
  /// [port] of this one.
  static String desktopRedirect(int port) => 'http://127.0.0.1:$port/login';

  static final _clientId = RegExp(r'^[0-9a-f]{32}$');

  static bool isClientId(String value) => _clientId.hasMatch(value);

  static const _scopes = [
    'playlist-read-private',
    'playlist-read-collaborative',
    'user-library-read',
    'user-follow-read',
    'playlist-modify-private',
    // Only for copying a library from another service.
    'user-library-modify',
    'user-follow-modify',
  ];

  /// What to ask for with Spotify's own app, which has a few names more.
  static const desktopScopes = [
    ..._scopes,
    'user-read-private',
    'playlist-read',
    'playlist-modify',
    'playlist-modify-public',
    // Only for songs, which play when the person turns that on.
    'streaming',
  ];

  final String clientId;
  final String redirect;

  /// Comes back with the answer, to tell it from one nobody asked for.
  final String state;

  /// Proves that who trades the code is who asked for it.
  final String verifier;

  Map<String, String> toJson() => {
    'clientId': clientId,
    'redirect': redirect,
    'state': state,
    'verifier': verifier,
  };

  Uri get page => Uri.https('accounts.spotify.com', '/authorize', {
    'client_id': clientId,
    'response_type': 'code',
    'redirect_uri': redirect,
    'state': state,
    'scope': (clientId == spotifyDesktopApp ? desktopScopes : _scopes).join(
      ' ',
    ),
    'code_challenge_method': 'S256',
    'code_challenge': _plain(sha256.convert(ascii.encode(verifier)).bytes),
  });

  /// Whether [uri] answers this sign-in.
  bool answeredBy(Uri uri) {
    final home = Uri.parse(redirect);
    return uri.scheme == home.scheme &&
        uri.host == home.host &&
        uri.port == home.port &&
        (uri.path == home.path || uri.path == '${home.path}/') &&
        uri.queryParameters['state'] == state;
  }

  /// What the code in [answer] is traded with, or null when the person said
  /// no.
  Map<String, String>? grant(Uri answer) {
    final code = answer.queryParameters['code'];
    return code == null || code.isEmpty
        ? null
        : {
            'grant_type': 'authorization_code',
            'code': code,
            'redirect_uri': redirect,
            'code_verifier': verifier,
          };
  }

  static String _random(int bytes) {
    final random = Random.secure();
    return _plain([for (var i = 0; i < bytes; i++) random.nextInt(256)]);
  }

  static String _plain(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

/// Waits on this device for the browser to come back from Spotify.
class SignInDoor {
  SignInDoor._(this._server);

  /// Listens at [port], or at any free one for 0. The page the browser ends
  /// on says [farewell], with a link [back] to the app where windows do not
  /// lie side by side.
  static Future<SignInDoor> open({
    required int port,
    required String farewell,
    required FutureOr<bool> Function(Uri uri) answer,
    ({String label, Uri uri})? back,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    server.listen((request) async {
      final response = request.response;
      try {
        final known =
            request.method == 'GET' && await answer(request.requestedUri);
        response
          ..statusCode = known ? HttpStatus.ok : HttpStatus.notFound
          ..headers.contentType = ContentType.html;
        if (known) {
          String plain(Object text) => const HtmlEscape(
            HtmlEscapeMode.attribute,
          ).convert(text.toString());
          response.write(
            '<!doctype html><meta charset="utf-8"><title>Coda</title>'
            '<meta name="viewport" content="width=device-width">'
            '<meta name="color-scheme" content="light dark">'
            '<body style="font:18px sans-serif;text-align:center;'
            'margin:20vh 24px">${plain(farewell)}',
          );
          if (back != null) {
            response.write(
              '<p><a href="${plain(back.uri)}" style="color:#ff2d55">'
              '${plain(back.label)}</a>',
            );
          }
        }
      } finally {
        await response.close();
      }
    }, onError: (Object _) {});
    return SignInDoor._(server);
  }

  final HttpServer _server;

  int get port => _server.port;

  /// Lets an answer under way finish.
  Future<void> close() => _server.close();
}
