part of 'music_player_service.dart';

/// The part of the playing item that repeats: from [start] to [end]. It
/// repeats once both are set.
class SongLoop {
  const SongLoop({this.start, this.end});

  final Duration? start;
  final Duration? end;

  bool get runs => start != null && end != null;

  @override
  bool operator ==(Object other) =>
      other is SongLoop && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
}

/// A-B repeat: plays one part of an item over and over until it is cleared or
/// another item plays.
class _MusicLoop {
  _MusicLoop(this.handler);

  /// The shortest part that repeats.
  static const shortest = Duration(milliseconds: 500);

  /// How long before the end of the item the part ends at the latest, so the
  /// engine never reaches its own end first.
  static const _tail = Duration(milliseconds: 250);

  /// From here on a timer waits for the end, which lies between two of the
  /// engine's positions.
  static const _near = Duration(milliseconds: 1500);

  /// The engine may stand this much before the end when the timer is due.
  static const _slack = Duration(milliseconds: 30);

  final MusicPlayerHandler handler;
  final current = ValueNotifier<SongLoop?>(null);

  String? _item;
  Timer? _timer;
  bool _returning = false;

  bool get runs => current.value?.runs ?? false;

  /// The latest end the playing item allows; null while its length is
  /// unknown.
  Duration? get _latest {
    final length = handler.mediaItem.value?.duration;
    return length == null || length <= Duration.zero ? null : length - _tail;
  }

  /// Starts the part at [at]. An end that no longer lies [shortest] after it
  /// goes.
  void setStart(Duration at) {
    if (!_begin()) return;
    var start = at.isNegative ? Duration.zero : at;
    if (_latest case final latest? when start > latest - shortest) {
      start = latest - shortest;
      if (start.isNegative) return;
    }
    final end = current.value?.end;
    _set(
      SongLoop(
        start: start,
        end: end != null && end - start >= shortest ? end : null,
      ),
    );
  }

  /// Ends the part at [at], or [shortest] after its start when [at] is
  /// earlier. Without a start it begins with the item.
  void setEnd(Duration at) {
    if (!_begin()) return;
    final start = current.value?.start ?? Duration.zero;
    var end = at < start + shortest ? start + shortest : at;
    if (_latest case final latest? when end > latest) end = latest;
    if (end - start < shortest) return;
    _set(SongLoop(start: start, end: end));
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _item = null;
    current.value = null;
  }

  /// Ends the loop once another item plays.
  void itemChanged(MediaItem? item) {
    if (_item != null && item?.id != _item) clear();
  }

  bool _begin() {
    final item = handler.mediaItem.value;
    if (item == null || handler._disposed || handler._currentKind.isLive) {
      return false;
    }
    if (_item != item.id) clear();
    _item = item.id;
    return true;
  }

  void _set(SongLoop loop) {
    _timer?.cancel();
    _timer = null;
    current.value = loop;
    if (!loop.runs) return;
    // A song prepared to follow would start when this one is near its end.
    unawaited(handler._cancelTransitions());
    handler._positionCheckDue = true;
  }

  /// Whether [onPosition] acts on a position near [estimate].
  bool wantsPosition(Duration estimate) => switch (current.value?.end) {
    final end? when runs => end - estimate <= _near + _near,
    _ => false,
  };

  void onPosition(Duration position) {
    final loop = current.value;
    if (loop == null || !loop.runs || _returning) return;
    final left = loop.end! - position;
    if (left <= _slack) {
      unawaited(_return());
    } else {
      _timer?.cancel();
      _timer = left > _near
          ? null
          : Timer(left * (1 / handler._sessionSpeed), _due);
    }
  }

  /// Asks the engine where it is: it may have paused or waited for data since
  /// the timer started.
  Future<void> _due() async {
    _timer = null;
    final generation = handler._playRequestGeneration;
    if (!runs || handler._player.state != PlaybackDeckState.playing) return;
    final position = await handler._currentPositionForPersist();
    if (generation != handler._playRequestGeneration || handler._disposed) {
      return;
    }
    onPosition(position);
  }

  Future<void> _return() async {
    final start = current.value?.start;
    if (start == null) return;
    _timer?.cancel();
    _timer = null;
    _returning = true;
    try {
      await handler.seek(start);
    } catch (error) {
      _log.w('Could not go back to the start of the part: $error');
    } finally {
      _returning = false;
    }
  }
}
