import 'dart:async';

import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/song_speakers.dart';

/// Offers speakers that get their songs by name beside the receivers the
/// platform finds, and leads what the player asks to the one in use.
class SpeakerTransport implements CastTransport {
  SpeakerTransport(this._platform, this._groups);

  final CastTransport _platform;
  final List<SongSpeakers> _groups;

  /// The lists all sides sent last.
  var _receivers = const <Object?>[];
  final _speakers = <SongSpeakers, List<Object?>>{};
  bool _receiving = false;

  SongSpeakers? get _playing =>
      _groups.where((speakers) => speakers.connected).firstOrNull;

  SongSpeakers? _owner(Object? deviceId) => _groups
      .where((speakers) => '$deviceId'.startsWith('${speakers.speakerKind}:'))
      .firstOrNull;

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final given = arguments ?? const <String, Object?>{};
    final playing = _playing;
    switch (method) {
      case 'state' || 'show':
        // Google's own dialog can start a session there.
        return _platform.invoke(method, arguments);
      case 'discover':
        await _discover(given);
        return null;
      case 'connect':
        final speakers = _owner(given['deviceId']);
        if (playing != null && !identical(playing, speakers)) {
          await playing.invoke('disconnect', const {});
        }
        if (speakers == null) return _platform.invoke(method, arguments);
        if (_receiving) await _platform.invoke('disconnect');
        await speakers.invoke(method, given);
        await _stayAwake(true);
        return null;
      case 'disconnect' when playing != null:
        await playing.invoke(method, given);
        await _stayAwake(false);
        return null;
    }
    return playing == null
        ? _platform.invoke(method, arguments)
        : playing.invoke(method, given);
  }

  Future<void> _discover(Map<String, Object?> given) async {
    final on = given['on'] == true, kinds = given['kinds'];
    if (!on) {
      _receivers = const [];
      _speakers.clear();
    }
    for (final speakers in _groups) {
      if (!on || kinds is! List || kinds.contains(speakers.speakerKind)) {
        unawaited(speakers.invoke('discover', {'on': on}));
      }
    }
    final own = {for (final speakers in _groups) speakers.speakerKind};
    await _platform.invoke('discover', {
      ...given,
      if (kinds is List)
        'kinds': [
          for (final kind in kinds)
            if (!own.contains(kind)) kind,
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
      'devices': [
        ..._receivers,
        for (final speakers in _groups) ...?_speakers[speakers],
      ],
    });
    out = StreamController<Object?>(
      sync: true,
      onListen: () {
        heard.add(
          _platform.events().listen((event) {
            if (event case {'devices': final List<Object?> devices}) {
              _receivers = devices;
              return lists();
            }
            if (event case {'connected': final bool receiving}) {
              _receiving = receiving;
            }
            final playing = _playing;
            // A receiver that says it is not in use says nothing about the
            // speaker that is.
            if (playing != null &&
                event is Map &&
                event['connected'] != true &&
                event['castLog'] == null) {
              return;
            }
            if (event case {'connected': true} when playing != null) {
              unawaited(playing.invoke('disconnect', const {}));
            }
            out.add(event);
          }, onError: out.addError),
        );
        for (final speakers in _groups) {
          heard.add(
            speakers.events.listen((event) {
              if (event case {'devices': final List<Object?> devices}) {
                _speakers[speakers] = devices;
                return lists();
              }
              if (event['connected'] == false) unawaited(_stayAwake(false));
              out.add(event);
            }),
          );
        }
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
