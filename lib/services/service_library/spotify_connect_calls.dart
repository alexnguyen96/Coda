part of 'spotify_library_client.dart';

/// Talks to the account's devices as Spotify's own apps do. Whether a device
/// did as told shows in the state it reports, not in the answer.
extension SpotifyConnectCalls on SpotifyLibraryClient {
  static const _state = '/connect-state/v1';

  /// What this installation is called among the devices.
  String get connectDevice => _pass.session.device;

  /// The account, as a device is told whose it is.
  String get connectUser => _pass.session.user;

  /// Where Spotify tells about the devices as things happen.
  Future<Uri> connectChannel() async {
    final response = await _web.send(
      () => http.Request(
        'GET',
        Uri.https('apresolve.spotify.com', '/', const {'type': 'dealer'}),
      ),
    );
    final host = switch (ServiceHttp.json(response)['dealer']) {
      [final String first, ...] when _spotifyHost(first) => first,
      _ => 'dealer.spotify.com:443',
    };
    return Uri.parse(
      'wss://$host/',
    ).replace(queryParameters: {'access_token': await _pass.access(_web)});
  }

  static bool _spotifyHost(String address) =>
      Uri.tryParse('wss://$address')?.host.endsWith('.spotify.com') ?? false;

  /// Joins the devices as one that only listens in on [connection], or says
  /// that it is still there, and returns what they are up to.
  Future<ConnectCluster> connectJoin(String connection, DateTime now) async =>
      SpotifyLibraryClient._parse(
        await _ask(
          'PUT',
          '$_state/devices/$connectDevice',
          accept: SpotifyLibraryClient._message,
          body: connectHello(
            device: connectDevice,
            app: 'Coda',
            client: _pass.session.clientId,
            now: now,
          ),
          headers: {'x-spotify-connection-id': connection},
        ),
        ConnectCluster.parse,
      );

  Future<void> _tell(String method, String path, Object body) => _ask(
    method,
    '$_state$path',
    body: utf8.encode(jsonEncode(body)),
    attempts: 1,
  );

  /// Sends [endpoint], such as `pause`, with [more] to the device [to].
  Future<void> connectCommand(
    String to,
    String endpoint, [
    Map<String, Object?> more = const {},
  ]) => _tell('POST', '/player/command/from/$connectDevice/to/$to', {
    'command': {
      'endpoint': endpoint,
      ...more,
      'logging_params': {
        'device_identifier': connectDevice,
        'command_id': _hex(16),
      },
    },
  });

  /// Plays the songs at [uris] on the device [to], the first from [position].
  Future<void> connectPlay(
    String to,
    List<String> uris, {
    Duration position = Duration.zero,
  }) => connectCommand(to, 'play', {
    'context': {
      'pages': [
        {
          'tracks': [
            for (final uri in uris) {'uri': uri},
          ],
        },
      ],
    },
    'play_origin': {
      'feature_identifier': 'coda',
      'device_identifier': connectDevice,
    },
    'options': {
      'license': 'on-demand',
      'skip_to': {'track_index': 0},
      'seek_to': position.inMilliseconds,
      'initially_paused': false,
      'player_options_override': {
        'shuffling_context': false,
        'repeating_context': false,
        'repeating_track': false,
      },
    },
  });

  /// Makes [to] the device that plays, without starting what it had.
  Future<void> connectWake(String to) =>
      _tell('POST', '/connect/transfer/from/$connectDevice/to/$to', const {
        'transfer_options': {'restore_paused': 'pause'},
      });

  Future<void> connectVolume(String to, double volume) => _tell(
    'PUT',
    '/connect/volume/from/$connectDevice/to/$to',
    {'volume': (volume.clamp(0.0, 1.0) * ConnectSpeaker.loudest).round()},
  );

  /// A pass for the device [device] made for the app [client], which signs it
  /// in to the account.
  Future<String> connectTokenFor({
    required String client,
    required String device,
  }) async {
    final answer = ServiceHttp.json(
      await _ask(
        'POST',
        '/device-auth/v1/refresh',
        type: 'text/plain;charset=UTF-8',
        body: utf8.encode(jsonEncode({'clientId': client, 'deviceId': device})),
        attempts: 1,
      ),
    );
    final token = answer['accessToken'];
    if (token is! String || token.isEmpty) {
      throw const ServiceException(ServiceProblem.refused);
    }
    return token;
  }

  /// A code the app [client] on a device trades for a sign-in of its own.
  Future<String> connectCodeFor(String client) async {
    final access = await _pass.access(_web);
    final response = await _web.send(
      () =>
          http.Request('POST', Uri.https('accounts.spotify.com', '/api/token'))
            ..bodyFields = {
              'grant_type': 'urn:ietf:params:oauth:grant-type:token-exchange',
              'subject_token': access,
              'subject_token_type':
                  'urn:ietf:params:oauth:token-type:access_token',
              'requested_token_type': _codeType,
              'resource': 'urn:spotify:resources:connect',
              'scope': 'streaming',
              'audience': client,
              'client_id': _pass.session.clientId,
            },
      attempts: 1,
    );
    if (response.statusCode != 200) {
      throw ServiceException(ServiceProblem.refused, response.statusCode);
    }
    final answer = ServiceHttp.json(response);
    final code = answer['access_token'], type = answer['issued_token_type'];
    if (code is! String ||
        code.isEmpty ||
        type is String && type != _codeType) {
      throw const ServiceException(ServiceProblem.refused);
    }
    return code;
  }

  static const _codeType = 'urn:spotify:params:oauth:authorization_code';

  static String _hex(int bytes) {
    final random = Random.secure();
    return [
      for (var i = 0; i < bytes; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }
}
