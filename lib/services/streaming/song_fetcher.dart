import 'dart:async';

import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_copies.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';
import 'package:mornye/services/streaming/stream_relay.dart';

/// Reads the next songs whole before they play, one after the other, so they
/// play on where the connection does not reach. They are kept like any song
/// that streamed ([SongCopies]).
class SongFetcher {
  SongFetcher({
    required StreamRelay relay,
    required SongCopies copies,
    required SongStreamResolver songs,
    required Future<SongStreamPlan?> Function(PlayableMedia media) plan,
  }) : _relay = relay,
       _copies = copies,
       _songs = songs,
       _plan = plan;

  /// Songs asked for in this quality are to take little data, and one read
  /// ahead may never play.
  static const _savingQuality = 'low';

  final StreamRelay _relay;
  final SongCopies _copies;
  final SongStreamResolver _songs;
  final Future<SongStreamPlan?> Function(PlayableMedia media) _plan;

  final _fetches = <String, SongFetch>{};
  int _turn = 0;

  /// Reads the first of [songs] in place of those named before. One named
  /// again goes on.
  void want(List<PlayableMedia> songs) {
    final turn = ++_turn;
    final next = songs.take(_copies.ahead).toList();
    final wanted = {for (final song in next) song.source};
    for (final source in _fetches.keys.toList()) {
      if (!wanted.contains(source)) _fetches.remove(source)!.stop();
    }
    if (next.isNotEmpty) unawaited(_run(next, () => turn == _turn));
  }

  Future<void> _run(List<PlayableMedia> songs, bool Function() current) async {
    for (final song in songs) {
      final fetch = _fetches[song.source] ?? await _start(song, current);
      await fetch?.done;
      if (!current()) return;
    }
  }

  Future<SongFetch?> _start(PlayableMedia song, bool Function() current) async {
    final plan = await _plan(song);
    if (plan == null || plan.quality == _savingQuality) return null;
    if (await _copies.find(song.source, plan: plan) != null) return null;
    final stream = await _songs.found(song);
    if (stream == null || !current()) return null;
    final keep = _copies.write(song.source, stream, plan.quality);
    if (keep == null) return null;
    return _fetches[song.source] = _relay.fetchSong(
      song.id,
      stream,
      renew: (refused) => _songs.renew(song, refused),
      keep: keep,
    );
  }

  /// Whether the song of [source] is read now, or was.
  bool reads(String source) => _fetches.containsKey(source);

  /// What was read of the song of [source], for an engine to go on from;
  /// null when that is nothing, or not of [stream].
  SongFetch? take(String source, SongStream stream) {
    final fetch = _fetches.remove(source);
    if (fetch == null || identical(fetch.stream, stream)) return fetch;
    fetch.stop();
    return null;
  }
}
