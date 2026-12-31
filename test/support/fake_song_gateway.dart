import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/stream_gateway.dart';
import 'package:mornye/services/streaming/song_stream.dart';

/// Opens every song at a new address, but for those in [failures] and the
/// ones held back by [gates].
class FakeSongGateway implements SongStreamGateway {
  final opened = <String>[];
  final closed = <String>[];
  final rejected = <String>[];
  final ahead = <List<String>>[];
  final kept = <String?>[];
  final failures = <String, SongStreamFailure>{};
  final gates = <String, Completer<void>>{};
  final _songs = <String, SongStream>{};

  @override
  bool casting = false;

  static String address(String title, [int time = 1]) =>
      'http://127.0.0.1:9/$title-$time/file.m4a';

  @override
  Future<String> open(PlayableMedia media) async {
    opened.add(media.title);
    final time = opened.where((title) => title == media.title).length;
    await gates[media.title]?.future;
    if (failures[media.title] case final failure?) {
      throw SongStreamException(failure);
    }
    final url = address(media.title, time);
    _songs[url] = SongStream(
      url: Uri.parse('https://media.example.invalid/secret-${media.title}'),
      container: 'm4a',
      codec: 'mp4a',
      bitrate: 128000,
      provider: 'fixture',
      providerName: 'Fixture',
    );
    return url;
  }

  @override
  Future<void> close(String mediaId) async => closed.add(mediaId);

  @override
  int get songsAhead => 2;

  @override
  void prepareAhead(List<PlayableMedia> songs) =>
      ahead.add([for (final song in songs) song.title]);

  @override
  void abandon({String? keep}) => kept.add(keep);

  @override
  SongStream? songAt(String address) => _songs[address];

  /// The whole files of songs, by the address they stream at.
  final files = <String, String>{};

  /// The titles of songs on their way to a file.
  final coming = <String>{};

  @override
  String? fileAt(String address) => files[address];

  @override
  bool arriving(PlayableMedia song) => coming.contains(song.title);

  @override
  void reject(String address) => rejected.add(address);

  @override
  Future<bool> lost(String address) async => false;

  @override
  final ValueListenable<LiveStreamInfo?> live = ValueNotifier(null);
}
