import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/utils/stream_source.dart';

/// Tells what happens to the song that plays, as the events extensions
/// follow: every song that began to play ends with one `skip` or `end`.
class ExtensionPlaybackEvents {
  ExtensionPlaybackEvents({
    required this.send,
    this.providerOf = _ownProvider,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final void Function(Map<String, Object?> event) send;

  /// Which extension the sound of a streamed song comes from.
  final String Function(MediaItem item) providerOf;
  final DateTime Function() _now;

  /// The player tells of a song and of its place apart; both are waited for.
  static const settle = Duration(milliseconds: 300);
  static const progress = Duration(seconds: 10);

  /// A move by less than this is the clock of the player, not the listener.
  static const _jump = Duration(seconds: 3);

  /// A song left this close to its end was heard to the end.
  static const _tail = Duration(seconds: 5);
  static const _mostNext = 5;

  MediaItem? _item, _nextItem;
  PlaybackState _state = PlaybackState(), _nextState = PlaybackState();

  /// When the changes that wait began.
  DateTime? _changed;
  Timer? _settling, _ticking;

  bool _begun = false, _playing = false;
  String _reason = 'play';
  int? _place;

  /// How long the song was heard until [_mark].
  Duration _heard = Duration.zero;
  DateTime? _mark;
  List<String> _queue = const [];

  static String _ownProvider(MediaItem item) =>
      parseStreamSource(_sourceOf(item))?.extensionId ?? '';

  static String _sourceOf(MediaItem item) =>
      item.extras?['source']?.toString() ?? item.id;

  static Object? _instanceOf(MediaItem? item) =>
      item == null ? null : item.extras?['playbackInstance'] ?? item.id;

  void update(MediaItem? item, PlaybackState state) {
    _nextItem = item;
    _nextState = state;
    _changed ??= _now();
    _settling ??= Timer(settle, _take);
  }

  /// The songs that come after the one that plays.
  void queue(Iterable<MediaItem> next) {
    final shown = next.take(_mostNext).toList(growable: false);
    final ids = [for (final item in shown) item.id];
    if (ids.join('\n') == _queue.join('\n')) return;
    _queue = ids;
    send({
      'type': 'queue',
      'timestamp_ms': _now().millisecondsSinceEpoch,
      'next': [for (final item in shown) describe(item)],
    });
  }

  /// The network is back.
  void online() =>
      send({'type': 'online', 'timestamp_ms': _now().millisecondsSinceEpoch});

  void dispose() {
    _settling?.cancel();
    _ticking?.cancel();
    if (_begun) _leave('end', 'stop', _now());
  }

  void _take() {
    _settling = null;
    final at = _changed!, item = _nextItem, state = _nextState;
    _changed = null;
    if (_instanceOf(item) != _instanceOf(_item)) {
      final place = state.queueIndex;
      if (_begun) {
        final finished = _finished(at);
        final (type, reason) = finished
            ? ('end', 'finished')
            : item == null
            ? ('end', 'stop')
            : (
                'skip',
                switch ((_place, place)) {
                  (final before?, final now?) when now == before + 1 =>
                    'forward',
                  (final before?, final now?) when now == before - 1 =>
                    'backward',
                  _ => 'other',
                },
              );
        _leave(type, reason, at);
        _reason = finished ? 'next' : 'skip';
      }
      _item = item;
      _heard = Duration.zero;
    } else {
      _count(at);
      if (_begun) {
        final expected = _positionOf(_state, _now()),
            actual = _positionOf(state, _now());
        final jump = actual - expected;
        if (jump.abs() > _jump &&
            state.processingState != AudioProcessingState.completed) {
          _tell(
            'seek',
            reason: jump.isNegative ? 'backward' : 'forward',
            position: actual,
          );
        }
      }
      // Its length or its tags can come later.
      _item = item;
    }
    _state = state;
    _place = state.queueIndex;
    final over = switch (state.processingState) {
      AudioProcessingState.completed => 'finished',
      AudioProcessingState.idle => 'stop',
      _ => null,
    };
    if (over != null) {
      if (_begun) _leave('end', _finished(at) ? 'finished' : over, at);
      _reason = 'play';
      return;
    }
    // A pause while a song loads is no pause of the listener.
    final wanted = _item != null && state.playing;
    final sounding =
        wanted && state.processingState == AudioProcessingState.ready;
    if (!_begun) {
      if (!sounding) return;
      _begun = true;
      _playing = true;
      _tell('start', reason: _reason);
    } else if (wanted != _playing) {
      _playing = wanted;
      _tell(wanted ? 'resume' : 'pause');
    }
    _mark = sounding ? _now() : null;
    _schedule();
  }

  void _count(DateTime at) {
    final mark = _mark;
    if (mark != null && at.isAfter(mark)) _heard += at.difference(mark);
    _mark = mark == null ? null : at;
  }

  void _schedule() {
    _ticking?.cancel();
    _ticking = null;
    if (_mark == null || !_begun) return;
    final into = Duration(
      microseconds: _heard.inMicroseconds % progress.inMicroseconds,
    );
    _ticking = Timer(progress - into, () {
      _count(_now());
      _tell('progress');
      _schedule();
    });
  }

  bool _finished(DateTime at) {
    final length = _item?.duration ?? Duration.zero;
    return length > Duration.zero && _positionOf(_state, at) >= length - _tail;
  }

  void _leave(String type, String reason, DateTime at) {
    _count(at);
    _tell(type, reason: reason, at: at);
    _ticking?.cancel();
    _ticking = null;
    _begun = false;
    _playing = false;
    _mark = null;
  }

  Duration _positionOf(PlaybackState state, DateTime at) {
    var position = state.updatePosition;
    if (state.playing && state.processingState == AudioProcessingState.ready) {
      final passed = at.difference(state.updateTime);
      if (!passed.isNegative) position += passed * state.speed;
    }
    final length = _item?.duration;
    return length != null && length > Duration.zero && position > length
        ? length
        : position;
  }

  void _tell(String type, {String? reason, Duration? position, DateTime? at}) {
    final item = _item!, time = at ?? _now();
    send({
      'type': type,
      'timestamp_ms': time.millisecondsSinceEpoch,
      'reason': ?reason,
      'track': describe(item),
      'position_ms': (position ?? _positionOf(_state, time)).inMilliseconds,
      'duration_ms': item.duration?.inMilliseconds ?? 0,
      'played_ms': _heard.inMilliseconds,
      'shuffle': _state.shuffleMode != AudioServiceShuffleMode.none,
      'origin': isStreamSource(_sourceOf(item)) ? 'stream' : 'library',
      'provider': providerOf(item),
    });
  }

  /// A song as extensions know songs. Where its file is stays in the app.
  static Map<String, Object?> describe(MediaItem item) {
    final source = parseStreamSource(_sourceOf(item));
    final tags = item.extras?['displayMetadata'];
    final cover = item.artUri;
    return {
      'id': source?.trackId ?? '',
      'provider_id': source?.extensionId ?? '',
      'kind': switch (mediaKindOf(item)) {
        MediaKind.song => 'track',
        final other => other.name,
      },
      'name': item.title,
      'artists': item.artist ?? '',
      'album_name': item.album ?? '',
      'isrc': tags is Map ? '${tags['isrc'] ?? ''}' : '',
      'duration_ms': item.duration?.inMilliseconds ?? 0,
      if (cover != null && cover.isScheme('https')) 'cover_url': '$cover',
    };
  }
}
