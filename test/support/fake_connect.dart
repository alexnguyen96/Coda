import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/wire_message.dart';
import 'package:mornye/services/spotify_connect/connect_channel.dart';
import 'package:mornye/utils/request_pace.dart';

/// Spotify as the linked account's devices meet there: remembers what is
/// asked of it and tells what the test says.
class FakeConnect implements ConnectLine {
  final asked = <http.Request>[];

  /// The devices by their id, as (name, volume or null for a fixed one).
  final devices = <String, (String, double?)>{
    'kitchen': ('Kitchen', 0.5),
    'den': ('Den', null),
  };
  String active = '';

  /// What the active device plays.
  ({String uri, int at, int length, bool playing, String by, String session})?
  song;

  /// Answers a request in place of this service; null leaves it to that.
  http.Response? Function(http.Request request)? answer;

  StreamController<Object?> _line = StreamController<Object?>();
  final sent = <Map<String, dynamic>>[];
  int lines = 0;

  /// The time there.
  DateTime Function() now = DateTime.now;
  DateTime _since = DateTime(2026);

  late final web = ServiceHttp(
    client: MockClient((request) async => _respond(request)),
    pace: RequestPace(Duration.zero),
    wait: (_) async {},
  );

  late final client = SpotifyLibraryClient(
    SpotifyPass(
      SpotifySession(
        clientId: spotifyDesktopApp,
        access: 'pass',
        refresh: 'again',
        expires: DateTime.now().add(const Duration(hours: 1)),
        user: 'ann',
        device: 'thisphone',
      ),
      onSession: (_) async {},
    ),
    web: web,
  );

  Future<T> talk<T>(Future<T> Function(SpotifyLibraryClient client) use) =>
      use(client);

  Future<ConnectLine> dial(Uri address) async {
    lines++;
    _line = StreamController<Object?>();
    say({
      'type': 'message',
      'uri': 'hm://pusher/v1/connections/abc',
      'headers': {'Spotify-Connection-Id': 'line-$lines'},
    });
    return this;
  }

  http.Response _respond(http.Request request) {
    asked.add(request);
    if (answer?.call(request) case final response?) return response;
    return switch (request.url) {
      Uri(host: 'apresolve.spotify.com') => http.Response(
        '{"dealer":["one-dealer.spotify.com:443"]}',
        200,
      ),
      Uri(host: 'clienttoken.spotify.com') => http.Response('', 404),
      Uri(path: final path) when path.contains('/connect-state/v1/devices/') =>
        http.Response.bytes(_cluster(), 200),
      _ => http.Response('{}', 200),
    };
  }

  /// The commands and other wishes for the devices, in short.
  List<String> get told => [
    for (final request in asked)
      if (request.url.path.split('/connect-state/v1/').lastOrNull
          case final path?
          when !path.startsWith('devices') &&
              request.url.path.contains('/connect-state/v1/'))
        [
          if (path.startsWith('player')) ...[
            ((jsonDecode(request.body) as Map)['command'] as Map)['endpoint'],
          ] else
            path.split('/')[1],
          path.split('/').last,
        ].join(' '),
  ];

  Map<String, dynamic> get lastCommand =>
      (jsonDecode(
                asked
                    .lastWhere((r) => r.url.path.contains('/player/command/'))
                    .body,
              )
              as Map<String, dynamic>)['command']
          as Map<String, dynamic>;

  /// The songs the last play command brought.
  List<String> get played => [
    for (final track
        in ((((asked
                                    .map(
                                      (r) =>
                                          r.url.path.contains(
                                            '/player/command/',
                                          )
                                          ? (jsonDecode(r.body)
                                                as Map)['command']
                                          : null,
                                    )
                                    .lastWhere(
                                      (c) =>
                                          c is Map && c['endpoint'] == 'play',
                                    )
                                as Map)['context']
                            as Map)['pages']
                        as List)
                    .single
                as Map)['tracks']
            as List)
      (track as Map)['uri'] as String,
  ];

  List<int> _cluster() {
    final time = now().millisecondsSinceEpoch;
    final message = WireWriter()
      ..number(1, time)
      ..text(2, active);
    if (song case final song?) {
      message.message(3, (state) {
        state
          ..number(1, _since.millisecondsSinceEpoch)
          ..message(7, (track) {
            track
              ..text(1, song.uri)
              ..text(6, song.by);
          })
          ..number(10, song.at)
          ..number(11, song.length)
          ..number(12, 1)
          ..number(13, song.playing ? 0 : 1)
          ..text(23, song.session);
      });
    }
    void device(String id, String name, double? volume, {bool hidden = false}) {
      message.message(4, (entry) {
        entry
          ..text(1, id)
          ..message(2, (about) {
            about
              ..number(1, 1)
              ..number(2, ((volume ?? 1) * 65535).round())
              ..text(3, name)
              ..message(4, (can) {
                if (hidden) can.number(12, 1);
                if (volume == null) can.number(13, 1);
              })
              ..text(15, 'Speaker One');
          });
      });
    }

    for (final MapEntry(key: id, value: (name, volume)) in devices.entries) {
      device(id, name, volume);
    }
    device('thisphone', 'Coda', 1, hidden: true);
    message.number(9, time);
    return message.take();
  }

  void say(Object message) => _line.add(jsonEncode(message));

  /// Tells everybody how things stand, as after a change.
  void push() => say({
    'type': 'message',
    'uri': 'hm://connect-state/v1/cluster',
    'headers': {'Transfer-Encoding': 'gzip'},
    'payloads': [
      base64.encode(gzip.encode((WireWriter()..bytes(1, _cluster())).take())),
    ],
  });

  /// [id] plays the song at [uri] from now on.
  void plays(
    String uri, {
    String on = 'kitchen',
    int at = 0,
    int length = 200000,
    bool playing = true,
    String by = 'context',
    String session = 'one',
  }) {
    active = on;
    _since = now();
    song = (
      uri: uri,
      at: at,
      length: length,
      playing: playing,
      by: by,
      session: session,
    );
    push();
  }

  /// The line breaks.
  Future<void> drop() => _line.close();

  @override
  Stream<Object?> get messages => _line.stream;
  @override
  void add(String message) =>
      sent.add(jsonDecode(message) as Map<String, dynamic>);
  @override
  Future<void> close() async {
    if (!_line.isClosed) unawaited(_line.close());
  }
}
