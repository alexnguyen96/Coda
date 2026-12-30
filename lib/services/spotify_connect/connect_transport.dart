import 'dart:async';

import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';

/// Offers the speakers of the linked account beside the receivers the
/// platform finds, and leads what the player asks to the one in use.
class ConnectTransport implements CastTransport {
  ConnectTransport(this._platform, this._connect);

  final CastTransport _platform;
  final SpotifyConnect _connect;

  /// The lists both sides sent last.
  var _receivers = const <Object?>[], _speakers = const <Object?>[];
  bool _receiving = false;

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final given = arguments ?? const <String, Object?>{};
    switch (method) {
      case 'state':
        return _platform.invoke(method, arguments);
      case 'discover':
        await _discover(given);
        return null;
      case 'connect':
        final speaker = SpotifyConnect.owns(given['deviceId']);
        if (_connect.connected && !speaker) {
          await _connect.invoke('disconnect', const {});
        }
        if (!speaker) return _platform.invoke(method, arguments);
        if (_receiving) await _platform.invoke('disconnect');
        await _connect.invoke(method, given);
        await _stayAwake(true);
        return null;
      case 'disconnect' when _connect.connected:
        await _connect.invoke(method, given);
        await _stayAwake(false);
        return null;
      case 'show':
        // Google's own dialog can start a session there.
        return _platform.invoke(method, arguments);
    }
    return _connect.connected
        ? _connect.invoke(method, given)
        : _platform.invoke(method, arguments);
  }

  Future<void> _discover(Map<String, Object?> given) async {
    final on = given['on'] == true, kinds = given['kinds'];
    if (!on || kinds is! List || kinds.contains(SpotifyConnect.kind)) {
      unawaited(_connect.invoke('discover', {'on': on}));
    }
    if (!on) _receivers = _speakers = const [];
    await _platform.invoke('discover', {
      ...given,
      if (kinds is List)
        'kinds': [
          for (final kind in kinds)
            if (kind != SpotifyConnect.kind) kind,
        ],
    });
  }

  /// The platform keeps the app running while a speaker plays, as it does
  /// for a receiver, where the system would stop it.
  Future<void> _stayAwake(bool on) async {
    try {
      await _platform.invoke('stayAwake', {'on': on});
    } on Object {
      // Only an iPhone knows it. Android runs the player as a service.
    }
  }

  @override
  Stream<Object?> events() {
    // ignore: close_sinks, the output listens as long as the app runs.
    late final StreamController<Object?> out;
    final heard = <StreamSubscription<Object?>>[];
    void lists() => out.add({
      'devices': [..._receivers, ..._speakers],
    });
    out = StreamController<Object?>(
      sync: true,
      onListen: () {
        heard
          ..add(
            _platform.events().listen((event) {
              if (event case {'devices': final List<Object?> devices}) {
                _receivers = devices;
                return lists();
              }
              if (event case {'connected': final bool receiving}) {
                _receiving = receiving;
              }
              // A receiver that says it is not in use says nothing about
              // the speaker that is.
              if (_connect.connected &&
                  event is Map &&
                  event['connected'] != true &&
                  event['castLog'] == null) {
                return;
              }
              if (event case {'connected': true} when _connect.connected) {
                unawaited(_connect.invoke('disconnect', const {}));
              }
              out.add(event);
            }, onError: out.addError),
          )
          ..add(
            _connect.events.listen((event) {
              if (event case {'devices': final List<Object?> devices}) {
                _speakers = devices;
                return lists();
              }
              if (event['connected'] == false) unawaited(_stayAwake(false));
              out.add(event);
            }),
          );
      },
      onCancel: () async {
        for (final subscription in heard) {
          await subscription.cancel();
        }
      },
    );
    return out.stream;
  }
}
