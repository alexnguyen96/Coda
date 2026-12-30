import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/song_clip_match.dart';
import 'package:mornye/services/song_clip_memory.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/stream_relay.dart';
import 'package:mornye/utils/logger.dart';

/// Asks the extension [extensionId] for the clip of [track].
typedef SongClipLookup =
    Future<Map<String, dynamic>?> Function(
      String extensionId,
      Map<String, dynamic> track, {
      required int maxHeight,
      String? id,
      List<String> skip,
      bool forceRefresh,
    });

/// The song a clip is wanted for.
@immutable
class SongClipRequest {
  const SongClipRequest({
    required this.track,
    required this.title,
    required this.artist,
    this.length,
    this.sound,
  });

  /// The song as extensions take one.
  final Map<String, dynamic> track;
  final String title;
  final String artist;
  final Duration? length;

  /// Where the song is read from, to line the clip up with it.
  final String? sound;

  /// The recording. Another file of it runs along the same way.
  String get key => [
    title.trim().toLowerCase(),
    artist.trim().toLowerCase(),
    length?.inSeconds ?? 0,
  ].join('|');
}

/// A clip that is ready to be shown.
class OpenSongClip {
  const OpenSongClip({
    required this.clip,
    required this.map,
    required this.address,
  });

  final SongClip clip;
  final SongClipMap map;

  /// Where a player opens the picture, on this device.
  final Uri address;
}

/// Finds the music videos of songs. An extension offers them, best first; the
/// one whose sound is the song's own is taken.
class SongClips {
  SongClips({
    this.lookup = PlatformBridge.getExtensionMusicVideo,
    StreamRelay? relay,
    SongClipMatcher? matcher,
    SongClipMemory? memory,
    DateTime Function()? now,
  }) : _relay = relay ?? StreamRelay(),
       _matcher = matcher ?? SongClipMatcher(),
       _memory = memory ?? SongClipMemory(),
       _now = now ?? DateTime.now;

  static final _log = AppLogger('SongClips');

  /// How many clips of an extension are compared with the song.
  static const _tries = 3;

  /// Clips whose sound cannot be read are still shown when they are as long
  /// as the song: they have no scenes of their own then.
  static const _sameLength = Duration(milliseconds: 1500);

  final SongClipLookup lookup;
  final StreamRelay _relay;
  final SongClipMatcher _matcher;
  final SongClipMemory _memory;
  final DateTime Function() _now;
  int _generation = 0;

  /// Nobody waits for the clip asked for last.
  void cancel() {
    _generation++;
    _matcher.cancel();
  }

  /// The clip of [request] from the first of [extensions] that has it; null
  /// when none has, or after [cancel]. Throws when no extension could say.
  Future<OpenSongClip?> open(
    SongClipRequest request, {
    required List<String> extensions,
    required int maxHeight,
  }) async {
    cancel();
    final generation = _generation;
    bool stopped() => generation != _generation;

    final known = await _memory.find(request.key);
    if (stopped()) return null;
    if (known != null) {
      final map = known.map;
      if (map == null) return null;
      if (extensions.contains(known.extensionId)) {
        try {
          final clip = await _ask(
            known.extensionId,
            request,
            maxHeight,
            id: known.id,
          );
          if (stopped()) return null;
          if (clip != null) return await _show(clip, map, request, maxHeight);
        } on Object catch (error) {
          if (stopped()) return null;
          _log.w('A clip seen before could not be opened: $error');
        }
      }
    }

    Object? problem;
    var unread = false;
    for (final extension in extensions) {
      final skip = <String>[];
      try {
        while (skip.length < _tries) {
          final clip = await _ask(extension, request, maxHeight, skip: skip);
          if (stopped()) return null;
          if (clip == null || skip.contains(clip.id)) break;
          final fit = await _fit(clip, request, maxHeight);
          if (stopped()) return null;
          final map = fit.map;
          if (map == null) {
            unread |= !fit.compared;
            skip.add(clip.id);
            continue;
          }
          unawaited(
            _memory.keep(
              request.key,
              extensionId: extension,
              id: clip.id,
              map: map,
            ),
          );
          return await _show(clip, map, request, maxHeight);
        }
      } on Object catch (error) {
        if (stopped()) return null;
        _log.w('No clip from $extension: $error');
        problem ??= error;
      }
    }
    if (problem != null) throw problem;
    // One that could not be compared may be the song's all the same.
    if (!unread) unawaited(_memory.keep(request.key));
    return null;
  }

  Future<SongClip?> _ask(
    String extension,
    SongClipRequest request,
    int maxHeight, {
    String? id,
    List<String> skip = const [],
    bool forceRefresh = false,
  }) async {
    final reply = await lookup(
      extension,
      request.track,
      maxHeight: maxHeight,
      id: id,
      skip: List.of(skip),
      forceRefresh: forceRefresh,
    );
    return reply == null
        ? null
        : SongClip.fromReply(extension, reply, now: _now());
  }

  /// The addresses of [clip] once its host refused them.
  Future<SongClip> _renew(
    SongClip clip,
    SongClipRequest request,
    int maxHeight,
  ) async =>
      await _ask(
        clip.extensionId,
        request,
        maxHeight,
        id: clip.id,
        forceRefresh: true,
      ) ??
      (throw const SongStreamException(SongStreamFailure.notFound));

  /// How [clip] runs along with the song, without a map when it is not of
  /// it, and whether their sound was compared.
  Future<({SongClipMap? map, bool compared})> _fit(
    SongClip clip,
    SongClipRequest request,
    int maxHeight,
  ) async {
    if (request.sound case final sound?) {
      final address = await _relay.openSong(
        'clip-sound',
        clip.sound,
        renew: (_) async => (await _renew(clip, request, maxHeight)).sound,
      );
      try {
        final match = await _matcher.match(sound, '$address');
        if (match != null) {
          return (map: match.fits ? match.map : null, compared: true);
        }
      } finally {
        await _relay.close('$address');
      }
    }
    final song = request.length;
    final length = clip.duration;
    final same =
        song != null && length != null && (song - length).abs() <= _sameLength;
    return (map: same ? SongClipMap.same(song) : null, compared: false);
  }

  Future<OpenSongClip> _show(
    SongClip clip,
    SongClipMap map,
    SongClipRequest request,
    int maxHeight,
  ) async => OpenSongClip(
    clip: clip,
    map: map,
    address: await _relay.openSong(
      'clip',
      clip.picture,
      renew: (_) async => (await _renew(clip, request, maxHeight)).picture,
    ),
  );

  /// Whether the picture of [clip] can still be read: iOS closes the
  /// addresses of an app it suspended.
  Future<bool> reaches(OpenSongClip clip) => _relay.reaches('${clip.address}');

  Future<void> close(OpenSongClip clip) => _relay.close('${clip.address}');

  Future<void> dispose() {
    cancel();
    return _relay.dispose();
  }
}
