import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyConnect');

/// Starts a Sonos that took a song from Spotify and does not play it. Only
/// its own play is pressed; the song stays Spotify's.
class SonosStart {
  SonosStart({http.Client? client, Future<void> Function(Duration time)? wait})
    : _client = client ?? http.Client(),
      _wait = wait ?? Future<void>.delayed;

  final http.Client _client;
  final Future<void> Function(Duration time) _wait;

  static const _service = 'urn:schemas-upnp-org:service:AVTransport:1';
  static final _state = RegExp(
    '<CurrentTransportState>([A-Z_]+)</CurrentTransportState>',
  );

  Future<void> ifSilent(String host) async {
    String? state;
    for (var second = 1; second <= 6; second++) {
      await _wait(const Duration(seconds: 1));
      final answer = await _ask(host, 'GetTransportInfo');
      state = _state.firstMatch(answer ?? '')?.group(1);
      if (state == 'PLAYING') return;
      // It says that it is on its way while it fetches the song.
      if (state != null && state != 'TRANSITIONING' && second >= 3) break;
    }
    if (state != 'PAUSED_PLAYBACK' && state != 'STOPPED') return;
    _log.i('A speaker took the song and stayed silent, starting it');
    await _ask(host, 'Play', '<Speed>1</Speed>');
  }

  Future<String?> _ask(String host, String action, [String more = '']) async {
    try {
      final response = await _client
          .post(
            Uri(
              scheme: 'http',
              host: host,
              port: 1400,
              path: '/MediaRenderer/AVTransport/Control',
            ),
            headers: {
              'content-type': 'text/xml; charset="utf-8"',
              'soapaction': '"$_service#$action"',
            },
            body:
                '<?xml version="1.0" encoding="utf-8"?>'
                '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"'
                ' s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
                '<s:Body><u:$action xmlns:u="$_service">'
                '<InstanceID>0</InstanceID>$more</u:$action></s:Body>'
                '</s:Envelope>',
          )
          .timeout(const Duration(seconds: 4));
      return response.body;
    } on Object catch (error) {
      _log.w('The speaker did not answer: ${error.runtimeType}');
      return null;
    }
  }
}
