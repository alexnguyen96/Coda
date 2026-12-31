import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/foundation.dart';
import 'package:mornye/services/service_library/wire_message.dart';

/// A device of the account that plays Spotify's songs by itself.
@immutable
class ConnectSpeaker {
  const ConnectSpeaker({
    required this.id,
    required this.name,
    this.model = '',
    this.volume,
  });

  final String id;
  final String name;
  final String model;

  /// From 0 to 1; null for one whose volume cannot be set from elsewhere.
  final double? volume;

  /// The loudest a device is, as Spotify counts.
  static const loudest = 65535;

  @override
  bool operator ==(Object other) =>
      other is ConnectSpeaker &&
      other.id == id &&
      other.name == name &&
      other.model == model &&
      other.volume == volume;

  @override
  int get hashCode => Object.hash(id, name, model, volume);
}

/// The song on the account's active device, as it was when Spotify said so.
@immutable
class ConnectSong {
  const ConnectSong({
    required this.uri,
    required this.position,
    this.duration = Duration.zero,
    this.playing = false,
    this.waiting = false,
    this.added = false,
    this.advert = false,
    this.session = '',
  });

  final String uri;
  final Duration position;
  final Duration duration;

  /// False for one that is paused.
  final bool playing;

  /// The device is still loading it.
  final bool waiting;

  /// Spotify chose it itself, after the songs it was given.
  final bool added;

  /// No song at all but an advertisement between two.
  final bool advert;

  /// Names the one time a list of songs was put on.
  final String session;
}

/// What Spotify knows of the account's devices and what they play.
@immutable
class ConnectCluster {
  const ConnectCluster({
    this.active = '',
    this.speakers = const [],
    this.song,
    this.at = 0,
  });

  /// Reads the message of that name. Throws a [FormatException] for another.
  factory ConnectCluster.parse(WireMessage message) {
    final now = message.number(9);
    final speakers = <ConnectSpeaker>[];
    for (final entry in message.messages(4)) {
      final id = entry.text(1), about = entry.message(2);
      final can = about.message(4);
      final name = about.text(3).trim();
      // A hidden one only listens in, as this app does.
      if (id.isEmpty || name.isEmpty || can.flag(12) || !about.flag(1)) {
        continue;
      }
      speakers.add(
        ConnectSpeaker(
          id: id,
          name: name,
          model: about.text(15).trim(),
          volume: can.flag(13)
              ? null
              : (about.number(2) / ConnectSpeaker.loudest).clamp(0.0, 1.0),
        ),
      );
    }
    speakers.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return ConnectCluster(
      active: message.text(2),
      speakers: List.unmodifiable(speakers),
      song: _song(message.message(3), now),
      at: message.number(1),
    );
  }

  /// What came through the channel as [payload], packed as [headers] say;
  /// null for what is no such message.
  static ConnectCluster? ofPush(String payload, Map<String, dynamic> headers) {
    try {
      var bytes = base64.decode(payload);
      if (headers['Transfer-Encoding'] == 'gzip') {
        bytes = Uint8List.fromList(gzip.decode(bytes));
      }
      return ConnectCluster.parse(WireMessage.parse(bytes).message(1));
    } on FormatException {
      return null;
    }
  }

  static ConnectSong? _song(WireMessage state, int now) {
    final track = state.message(7);
    final uri = track.text(1);
    if (uri.isEmpty) return null;
    final playing = state.flag(12) && !state.flag(13);
    final said = state.number(1);
    final duration = Duration(milliseconds: state.number(11));
    var position = Duration(milliseconds: state.number(10));
    // It has played on since the device said where it was.
    if (playing && said > 0 && now > said) {
      position += Duration(milliseconds: now - said);
    }
    return ConnectSong(
      uri: uri,
      position: duration > Duration.zero && position > duration
          ? duration
          : position,
      duration: duration,
      playing: playing,
      waiting: state.flag(14),
      added: track.text(6) == 'autoplay',
      advert: _isAdvert(track),
      session: state.text(23),
    );
  }

  /// Some have an address like that of a song.
  static bool _isAdvert(WireMessage track) =>
      track.text(1).startsWith('spotify:ad:') ||
      track.text(6) == 'ad' ||
      track
          .messages(3)
          .any(
            (about) =>
                about.text(1) == 'ad_id' ||
                about.text(1) == 'is_advertisement' && about.text(2) == 'true',
          );

  /// The device that plays, or did last; empty when none does.
  final String active;
  final List<ConnectSpeaker> speakers;
  final ConnectSong? song;

  /// When it changed, in milliseconds by Spotify's clock.
  final int at;

  ConnectSpeaker? speaker(String id) {
    for (final speaker in speakers) {
      if (speaker.id == id) return speaker;
    }
    return null;
  }
}

/// What this app says of itself to be told about the others: that it is
/// there, plays nothing and need not be listed.
Uint8List connectHello({
  required String device,
  required String app,
  required String client,
  required DateTime now,
}) =>
    (WireWriter()
          ..message(2, (self) {
            self.message(1, (about) {
              about
                ..text(3, app)
                ..message(4, (can) {
                  can
                    ..number(7, 1)
                    ..number(12, 1)
                    ..number(23, 1);
                })
                ..number(7, 1)
                ..text(10, device)
                ..text(13, client);
            });
          })
          // As a member that keeps to the state of the devices.
          ..number(3, 2)
          ..number(5, 1)
          ..number(12, now.millisecondsSinceEpoch))
        .take();
