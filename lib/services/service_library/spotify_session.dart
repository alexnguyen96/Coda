import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/wire_message.dart';

/// Spotify's own app for computers. Its sign-in is open to every account and
/// reads the library the way that app does. An app of the person's own has
/// the public interface instead, which Spotify keeps for Premium.
const spotifyDesktopApp = '65b708073fc0480ea92a077233ca87bd';

/// A sign-in at Spotify.
class SpotifySession {
  const SpotifySession({
    required this.clientId,
    required this.access,
    required this.refresh,
    required this.expires,
    this.user = '',
    this.device = '',
  });

  static SpotifySession? fromJson(Map<String, dynamic> json) {
    final clientId = json['clientId'], access = json['access'];
    final refresh = json['refresh'];
    final user = json['user'], device = json['device'];
    final expires = DateTime.tryParse('${json['expires']}');
    if (clientId is! String ||
        access is! String ||
        refresh is! String ||
        expires == null) {
      return null;
    }
    return SpotifySession(
      clientId: clientId,
      access: access,
      refresh: refresh,
      expires: expires,
      user: user is String ? user : '',
      device: device is String ? device : '',
    );
  }

  final String clientId;
  final String access;
  final String refresh;
  final DateTime expires;

  /// The id of the account, which Spotify tells with the sign-in of its own
  /// app only.
  final String user;

  /// What this installation is called there, the same for as long as the
  /// sign-in lasts.
  final String device;

  /// Whether it is the sign-in of Spotify's own app.
  bool get isDesktop => clientId == spotifyDesktopApp;

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'access': access,
    'refresh': refresh,
    'expires': expires.toIso8601String(),
    if (user.isNotEmpty) 'user': user,
    if (device.isNotEmpty) 'device': device,
  };
}

/// Trades a sign-in code for a session, or the session [before] for a new
/// one.
Future<SpotifySession> requestSpotifySession(
  ServiceHttp web, {
  required String clientId,
  required Map<String, String> grant,
  SpotifySession? before,
}) async {
  final response = await _askForSession(web, clientId, grant);
  // Both a code that is used up and a sign-in taken back answer 400.
  if (response.statusCode == 400 || response.statusCode == 401) {
    throw ServiceException(ServiceProblem.signedOut, response.statusCode);
  }
  return _session(response, clientId, before);
}

Future<http.Response> _askForSession(
  ServiceHttp web,
  String clientId,
  Map<String, String> grant,
) => web.send(
  () =>
      http.Request('POST', Uri.https('accounts.spotify.com', '/api/token'))
        ..bodyFields = {...grant, 'client_id': clientId},
);

SpotifySession _session(
  http.Response response,
  String clientId, [
  SpotifySession? before,
]) {
  if (response.statusCode != 200) {
    throw ServiceException(ServiceProblem.unexpected, response.statusCode);
  }
  final json = ServiceHttp.json(response);
  final access = json['access_token'], next = json['refresh_token'];
  final seconds = json['expires_in'], user = json['username'];
  if (access is! String || access.isEmpty) {
    throw const ServiceException(ServiceProblem.unexpected);
  }
  return SpotifySession(
    clientId: clientId,
    access: access,
    // Spotify hands out a new refresh token only some of the time.
    refresh: next is String && next.isNotEmpty ? next : before?.refresh ?? '',
    expires: DateTime.now().add(
      Duration(seconds: seconds is num ? seconds.toInt() : 3600),
    ),
    // A renewal does not repeat it.
    user: user is String && user.isNotEmpty ? user : before?.user ?? '',
    device:
        before?.device ??
        (clientId == spotifyDesktopApp ? _randomHex(bytes: 20) : ''),
  );
}

String _randomHex({required int bytes}) {
  final random = Random.secure();
  return [
    for (var i = 0; i < bytes; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// A sign-in the person confirms on any device they like, by entering a code
/// on Spotify's page.
class SpotifyCode {
  SpotifyCode({
    required this.code,
    required this.page,
    required this.address,
    required this.interval,
    required this.end,
    required String secret,
  }) : _secret = secret;

  static Future<SpotifyCode> request(
    ServiceHttp web, {
    required List<String> scopes,
  }) async {
    final response = await web.send(
      () =>
          http.Request(
              'POST',
              Uri.https('accounts.spotify.com', '/oauth2/device/authorize'),
            )
            ..bodyFields = {
              'client_id': spotifyDesktopApp,
              'scope': scopes.join(' '),
            },
    );
    if (response.statusCode != 200) {
      throw ServiceException(ServiceProblem.unexpected, response.statusCode);
    }
    final json = ServiceHttp.json(response);
    final secret = json['device_code'], code = json['user_code'];
    final address = Uri.tryParse('${json['verification_uri']}');
    final page = Uri.tryParse('${json['verification_uri_complete']}');
    final interval = json['interval'], lasts = json['expires_in'];
    if (secret is! String ||
        code is! String ||
        address == null ||
        !address.isScheme('https')) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    return SpotifyCode(
      code: code,
      address: '${address.host}${address.path}',
      page: page != null && page.isScheme('https') ? page : address,
      interval: Duration(seconds: interval is int ? max(interval, 1) : 5),
      end: DateTime.now().add(Duration(seconds: lasts is int ? lasts : 600)),
      secret: secret,
    );
  }

  /// What the person enters.
  final String code;

  /// Where they enter it, short enough to type.
  final String address;

  /// The same page with the code filled in.
  final Uri page;

  /// How long to wait before the next call of [ask].
  Duration interval;
  final DateTime end;
  final String _secret;

  /// The session once the person has said yes, null until they have. Says
  /// that nobody is signed in when they said no or took too long.
  Future<SpotifySession?> ask(ServiceHttp web) async {
    final response = await _askForSession(web, spotifyDesktopApp, {
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      'device_code': _secret,
    });
    if (response.statusCode == 400) {
      final error = ServiceHttp.json(response)['error'];
      if (error == 'authorization_pending') return null;
      if (error == 'slow_down') {
        interval += const Duration(seconds: 5);
        return null;
      }
      throw const ServiceException(ServiceProblem.signedOut, 400);
    }
    return _session(response, spotifyDesktopApp);
  }
}

/// Holds a sign-in for everyone who sends requests with it, and renews it
/// once for all of them, as a renewal uses up what it is asked with.
class SpotifyPass {
  SpotifyPass(this._session, {required this.onSession});

  SpotifySession _session;
  SpotifySession get session => _session;

  /// Keeps a renewed session.
  final Future<void> Function(SpotifySession session) onSession;
  Future<void>? _renewing;

  String? _badge;
  DateTime _badgeEnd = DateTime(0);
  Future<void>? _badging;

  /// What to sign a request with now. [refused] is a token Spotify has just
  /// turned down.
  Future<String> access(ServiceHttp web, {String? refused}) async {
    final soon = DateTime.now().add(const Duration(minutes: 1));
    if (_session.access == refused || _session.expires.isBefore(soon)) {
      await (_renewing ??= _renew(web).whenComplete(() => _renewing = null));
    }
    return _session.access;
  }

  Future<void> _renew(ServiceHttp web) async {
    _session = await requestSpotifySession(
      web,
      clientId: _session.clientId,
      grant: {'grant_type': 'refresh_token', 'refresh_token': _session.refresh},
      before: _session,
    );
    await onSession(_session);
  }

  /// What names the app beside the person, or null when Spotify hands out
  /// none, which its library service has put up with so far.
  Future<String?> badge(ServiceHttp web, {String? refused}) async {
    if (_badge != null && _badge == refused) _badgeEnd = DateTime(0);
    if (_badgeEnd.isBefore(DateTime.now())) {
      await (_badging ??= _fetchBadge(web).whenComplete(() => _badging = null));
    }
    return _badge;
  }

  Future<void> _fetchBadge(ServiceHttp web) async {
    final body = WireWriter()
      ..number(1, 1)
      ..message(2, (client) {
        client
          ..text(1, '0.0.0')
          ..text(2, _session.clientId)
          ..message(3, (sdk) {
            sdk
              // The kind of computer, of which nothing more has to be told.
              ..message(1, (platform) => platform.message(3, (_) {}))
              ..text(2, _session.device);
          });
      });
    final bytes = body.take();
    _badge = null;
    var lasts = const Duration(minutes: 10);
    try {
      final response = await web.send(
        () =>
            http.Request(
                'POST',
                Uri.https('clienttoken.spotify.com', '/v1/clienttoken'),
              )
              ..headers['accept'] = 'application/x-protobuf'
              ..headers['content-type'] = 'application/x-protobuf'
              ..bodyBytes = bytes,
      );
      if (response.statusCode == 200) {
        final answer = WireMessage.parse(response.bodyBytes);
        final granted = answer.message(2);
        final token = granted.text(1);
        if (answer.number(1) == 1 && token.isNotEmpty) {
          _badge = token;
          final seconds = granted.number(2);
          lasts = Duration(seconds: seconds > 0 ? seconds : 3600);
        }
      }
    } on FormatException {
      // Goes without one.
    } on ServiceException catch (error) {
      if (error.problem == ServiceProblem.offline) rethrow;
    }
    _badgeEnd = DateTime.now().add(lasts);
  }
}

/// The 16 bytes behind an id of Spotify's, written as hex; null for what is
/// no id.
String? spotifyHexId(String id) {
  if (id.length != 22) return null;
  var value = BigInt.zero;
  for (final unit in id.codeUnits) {
    final digit = _digits.indexOf(String.fromCharCode(unit));
    if (digit < 0) return null;
    value = value * _base + BigInt.from(digit);
  }
  final hex = value.toRadixString(16).padLeft(32, '0');
  return hex.length == 32 ? hex : null;
}

/// The id in 22 letters and digits for its 16 [bytes].
String? spotifyId(List<int> bytes) {
  if (bytes.length != 16) return null;
  var value = bytes.fold(
    BigInt.zero,
    (value, byte) => (value << 8) | BigInt.from(byte),
  );
  final letters = List.filled(22, '0');
  for (var i = 21; i >= 0; i--) {
    letters[i] = _digits[(value % _base).toInt()];
    value ~/= _base;
  }
  return letters.join();
}

final _base = BigInt.from(62);
const _digits =
    '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
