part of 'music_player_service.dart';

/// Jumps over the parts of an episode the listener does not want to hear,
/// each once: whoever goes back into one hears it.
class _MusicSkips {
  _MusicSkips(this.handler);

  /// Every position counts from this long before a part.
  static const _near = Duration(seconds: 2);

  /// So close to its end a part plays out.
  static const _rest = Duration(milliseconds: 1500);

  /// An episode reaches its end by itself: a jump ends this long before.
  static const _tail = Duration(seconds: 1);

  /// How long a lookup that failed waits for the next.
  static const _retry = Duration(minutes: 1);

  final MusicPlayerHandler handler;
  final _done = <String>{};
  final _clock = Stopwatch()..start();
  List<MediaSkip> _skips = const [];
  MediaSkipLoader? _loader;
  String? _item;
  Duration? _length;
  Duration? _failedAt;
  int _lookup = 0;
  bool _jumping = false;

  bool _ahead(MediaSkip skip, Duration position) =>
      position < skip.end - _rest && !_done.contains(skip.id);

  /// Whether [onPosition] acts on a position near [estimate].
  bool wantsPosition(Duration estimate) => _skips.any(
    (skip) => _ahead(skip, estimate) && skip.start - estimate <= _near,
  );

  void onPosition(Duration position) {
    final loader = handler._dependencies.skips.loader;
    final media = handler._current;
    final length = handler.mediaItem.value?.duration;
    if (loader == null ||
        media == null ||
        media.kind != MediaKind.episode ||
        length == null ||
        length <= Duration.zero) {
      _forget();
      return;
    }
    if (media.id != _item) _done.clear();
    final failedAt = _failedAt;
    if (media.id != _item ||
        length != _length ||
        !identical(loader, _loader) ||
        failedAt != null && _clock.elapsed - failedAt >= _retry) {
      _forget();
      _item = media.id;
      _length = length;
      _loader = loader;
      unawaited(_find(loader, media, length));
      return;
    }
    if (_jumping ||
        handler._loop.runs ||
        handler._player.state != PlaybackDeckState.playing) {
      return;
    }
    for (final skip in _skips) {
      if (position >= skip.start && _ahead(skip, position)) {
        _done.add(skip.id);
        unawaited(_jump(media, skip, position, length));
        return;
      }
    }
  }

  void _forget() {
    if (_item == null) return;
    _lookup++;
    _skips = const [];
    _item = null;
    _failedAt = null;
  }

  Future<void> _find(
    MediaSkipLoader loader,
    PlayableMedia media,
    Duration length,
  ) async {
    final lookup = _lookup;
    List<MediaSkip>? found;
    try {
      found = await loader(media, length);
    } catch (error) {
      _log.w('Could not look up what to skip: $error');
    }
    if (lookup != _lookup || handler._disposed) return;
    if (found == null) {
      _failedAt = _clock.elapsed;
    } else {
      _skips = found;
    }
  }

  Future<void> _jump(
    PlayableMedia media,
    MediaSkip skip,
    Duration from,
    Duration length,
  ) async {
    final last = length - _tail;
    final to = skip.end > last ? last : skip.end;
    if (to <= from) return;
    _jumping = true;
    try {
      await handler.seek(to);
      handler._runtime.notifySkippedPart((
        mediaId: media.id,
        part: skip.part,
        from: from,
      ));
    } catch (error) {
      _log.w('Could not skip a part: $error');
    } finally {
      _jumping = false;
    }
  }

  /// Goes back to where a jump began; the part plays then.
  Future<void> undo(SkippedPart skipped) async {
    if (handler._current?.id == skipped.mediaId) {
      await handler.seek(skipped.from);
    }
  }
}
