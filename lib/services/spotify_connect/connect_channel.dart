import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/spotify_connect/connect_cluster.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyConnect');

/// Lets a conversation with Spotify run as the linked account.
typedef ConnectTalk =
    Future<T> Function<T>(Future<T> Function(SpotifyLibraryClient client) use);

/// An open line to Spotify.
abstract interface class ConnectLine {
  Stream<Object?> get messages;
  void add(String message);
  Future<void> close();
}

class _SocketLine implements ConnectLine {
  _SocketLine(this._socket);

  static Future<ConnectLine> dial(Uri address) async {
    // ignore: close_sinks, [close] does.
    final socket = await WebSocket.connect(
      '$address',
    ).timeout(const Duration(seconds: 15));
    // Notices a network that has gone away without a word.
    socket.pingInterval = const Duration(seconds: 30);
    return _SocketLine(socket);
  }

  final WebSocket _socket;

  @override
  Stream<Object?> get messages => _socket;
  @override
  void add(String message) => _socket.add(message);
  @override
  Future<void> close() async => await _socket.close();
}

/// Keeps up with the account's devices for as long as it is open. This app
/// joins them unseen, as one that plays nothing, which is what Spotify tells
/// the others' doings to.
class ConnectChannel {
  ConnectChannel({
    required this.talk,
    Future<ConnectLine> Function(Uri address) dial = _SocketLine.dial,
    DateTime Function() now = DateTime.now,
  }) : _dial = dial,
       _now = now;

  final ConnectTalk talk;
  final Future<ConnectLine> Function(Uri address) _dial;
  final DateTime Function() _now;

  /// How often Spotify hears that this app is still there.
  static const _beatEvery = Duration(seconds: 30);
  static const _nameWithin = Duration(seconds: 10);
  static const _rests = [1, 3, 10, 30];

  final _clusters = StreamController<ConnectCluster>.broadcast(sync: true);
  ConnectCluster _last = const ConnectCluster();
  bool _wanted = false;
  Future<void>? _opening;
  ConnectLine? _line;
  StreamSubscription<Object?>? _listening;
  String _connection = '';
  Timer? _beat;
  Timer? _again;
  int _losses = 0;

  Stream<ConnectCluster> get clusters => _clusters.stream;
  ConnectCluster get last => _last;

  /// Throws a [ServiceException] when Spotify cannot be reached.
  Future<void> open() async {
    _wanted = true;
    if (_line == null) await _open();
  }

  Future<void> _open() =>
      _opening ??= _connect().whenComplete(() => _opening = null);

  Future<void> _connect() async {
    _again?.cancel();
    final ConnectLine line;
    try {
      line = await talk(
        (client) async => await _dial(await client.connectChannel()),
      );
    } on Object catch (error) {
      if (error is IOException || error is TimeoutException) {
        throw const ServiceException(ServiceProblem.offline);
      }
      rethrow;
    }
    if (!_wanted) return line.close();
    final named = Completer<String>();
    _line = line;
    _listening = line.messages.listen(
      (message) => _read(line, message, named),
      onDone: () => _lost(line),
      onError: (Object _) => _lost(line),
      cancelOnError: true,
    );
    try {
      _connection = await named.future.timeout(_nameWithin);
      await refresh();
    } on Object catch (error) {
      _hangUp();
      if (error is TimeoutException) {
        throw const ServiceException(ServiceProblem.slow);
      }
      rethrow;
    }
    _losses = 0;
    if (!identical(_line, line)) return;
    _beat = Timer.periodic(_beatEvery, (_) => unawaited(_tryRefresh()));
  }

  /// Asks what the devices are up to now.
  Future<void> refresh() async {
    final connection = _connection;
    if (connection.isEmpty) return;
    _adopt(await talk((client) => client.connectJoin(connection, _now())));
  }

  Future<void> _tryRefresh() async {
    try {
      await refresh();
    } on Object catch (error) {
      _log.w('Spotify did not tell about the devices: $error');
    }
  }

  void _adopt(ConnectCluster cluster) {
    // An answer can cross with newer news.
    if (!_wanted || cluster.at < _last.at) return;
    _last = cluster;
    _clusters.add(cluster);
  }

  void _read(ConnectLine line, Object? message, Completer<String> named) {
    if (message is! String || !identical(line, _line)) return;
    final Object? json;
    try {
      json = jsonDecode(message);
    } on FormatException {
      return;
    }
    switch (json) {
      case {'type': 'ping'}:
        line.add('{"type":"pong"}');
      case {'type': 'request', 'key': final String key}:
        // Nobody can make this app play anything.
        line.add(
          jsonEncode({
            'type': 'reply',
            'key': key,
            'payload': {'success': false},
          }),
        );
      case {
        'type': 'message',
        'uri': final String uri,
        'headers': final Map<String, dynamic> headers,
      }:
        if (uri.startsWith('hm://pusher/v1/connections/')) {
          final name = headers['Spotify-Connection-Id'];
          if (name is String && !named.isCompleted) named.complete(name);
        } else if (uri.startsWith('hm://connect-state/v1/cluster')) {
          if (json['payloads'] case [final String payload, ...]) {
            final cluster = ConnectCluster.ofPush(payload, headers);
            if (cluster != null) _adopt(cluster);
          }
        }
    }
  }

  void _lost(ConnectLine line) {
    if (!identical(line, _line)) return;
    _hangUp();
    if (!_wanted || _opening != null) return;
    _redial();
  }

  void _redial() {
    final rest = _rests[_losses.clamp(0, _rests.length - 1)];
    _losses++;
    _again?.cancel();
    _again = Timer(Duration(seconds: rest), () async {
      if (!_wanted || _line != null) return;
      try {
        await _open();
      } on Object catch (error) {
        _log.w('Spotify cannot be reached: $error');
        if (_wanted) _redial();
      }
    });
  }

  void _hangUp() {
    _beat?.cancel();
    _beat = null;
    _connection = '';
    unawaited(_listening?.cancel());
    _listening = null;
    final line = _line;
    _line = null;
    if (line != null) {
      unawaited(line.close().catchError((Object _) {}));
    }
  }

  /// Ends the line, until it is opened again.
  void close() {
    _wanted = false;
    _again?.cancel();
    _losses = 0;
    _last = const ConnectCluster();
    _hangUp();
  }
}
