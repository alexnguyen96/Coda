import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/collection_suggestions.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/network_stream_quality.dart';
import 'package:mornye/services/song_clip_picture.dart';
import 'package:mornye/services/song_clip_sync.dart';
import 'package:mornye/services/song_clips.dart';
import 'package:mornye/services/song_picture_in_picture.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SongClip');

/// Finds the clips. A test gives its own.
final songClipsProvider = Provider<SongClips>((ref) {
  final clips = SongClips();
  ref.onDispose(() => unawaited(clips.dispose()));
  return clips;
});

/// Makes the player of a clip's picture.
final clipPictureProvider = Provider<ClipPicture Function(OpenSongClip)>(
  (ref) => VideoClipPicture.new,
);

/// The song a clip is looked for, as the player has it now; null while it is
/// loading and for anything that does not play from this device.
final songClipRequestProvider = Provider<SongClipRequest? Function()>((ref) {
  final runtime = ref.watch(musicPlayerRuntimeProvider);
  return () {
    final handler = runtime.handler;
    final media = handler?.currentMedia;
    final sound = handler?.soundSource;
    if (media == null || sound == null || !media.kind.isSong) return null;
    final length = handler!.mediaItem.value?.duration ?? media.duration;
    final track = streamedTrack(media);
    return SongClipRequest(
      track: {
        if (track != null) ...collectionSuggestionSeedJson(track),
        'name': media.title,
        'artists': media.artist,
        'album_name': media.album,
        'duration_ms': ?length?.inMilliseconds,
      },
      title: media.title,
      artist: media.artist,
      length: length,
      sound: sound,
    );
  };
});

/// The enabled extensions that know music videos.
final songClipExtensionsProvider = Provider<List<String>>((ref) {
  if (isDesktopPlatform) return const [];
  // One text, as two lists of the same names are not equal.
  final ids = ref.watch(
    extensionProvider.select(
      (state) => [
        for (final extension in state.extensions)
          if (extension.enabled && extension.hasMusicVideos) extension.id,
      ].join('\n'),
    ),
  );
  return ids.isEmpty ? const [] : ids.split('\n');
});

/// Whether the song playing can have a clip shown in its cover's place.
final songClipAvailableProvider = Provider<bool>((ref) {
  if (ref.watch(songClipExtensionsProvider).isEmpty) return false;
  if (ref.watch(activeRemotePlaybackProvider) != null) return false;
  final item = ref.watch(currentMediaItemProvider).value;
  return item != null && mediaKindOf(item).isSong;
});

enum SongClipPhase {
  /// Songs show their covers.
  off,

  /// The clip is looked for or loading.
  looking,

  /// The song has none.
  none,

  /// It has not been possible to look, or to show it.
  failed,
  ready,
}

@immutable
class SongClipState {
  const SongClipState({
    this.phase = SongClipPhase.off,
    this.title = '',
    this.picture,
    this.shown = false,
  });

  final SongClipPhase phase;

  /// What the clip is called where it comes from.
  final String title;
  final ClipPicture? picture;

  /// Whether the clip has a picture for this moment of the song.
  final bool shown;

  bool get on => phase != SongClipPhase.off;

  @override
  bool operator ==(Object other) =>
      other is SongClipState &&
      other.phase == phase &&
      other.title == title &&
      identical(other.picture, picture) &&
      other.shown == shown;

  @override
  int get hashCode => Object.hash(phase, title, picture, shown);
}

/// Shows music videos in place of covers once it is switched on, from song to
/// song until it is switched off again. A clip is only looked for while a
/// player shows it, and stands still in the background.
final songClipProvider = NotifierProvider<SongClipNotifier, SongClipState>(
  SongClipNotifier.new,
);

class SongClipNotifier extends Notifier<SongClipState> {
  /// Songs are skipped faster than their clips are found.
  static const _settles = Duration(milliseconds: 600);
  static const _look = Duration(milliseconds: 500);

  final _viewers = <Object>{};
  late SongClips _clips;
  AppLifecycleListener? _lifecycle;
  Timer? _start;
  String? _startsFor;
  Timer? _follow;
  SongClipSync? _sync;
  OpenSongClip? _clip;

  /// The song the clip is of, or was looked for.
  String? _song;
  bool _background = false;
  int _generation = 0;

  @override
  SongClipState build() {
    _clips = ref.watch(songClipsProvider);
    ref.listen(currentMediaItemProvider, (_, _) => _changed());
    ref.listen(songClipAvailableProvider, (_, _) => _changed());
    ref.listen(playbackLoadingProvider, (_, _) => _changed());
    ref.listen(
      playbackStateProvider,
      (_, _) => _song == null ? _changed() : _tick(),
    );
    final small = SongPictureInPicture.instance.shown;
    small.addListener(_tick);
    ref.onDispose(() {
      small.removeListener(_tick);
      _lifecycle?.dispose();
      _start?.cancel();
      _release();
    });
    return const SongClipState();
  }

  bool get _seen =>
      _viewers.isNotEmpty &&
      (!_background || SongPictureInPicture.instance.shown.value);

  void toggle() => state.on ? turnOff() : turnOn();

  void turnOn() {
    if (state.on) return;
    _lifecycle ??= AppLifecycleListener(
      onHide: () => _inBackground(true),
      onShow: () => _inBackground(false),
    );
    state = const SongClipState(phase: SongClipPhase.looking);
    _changed();
  }

  void turnOff() {
    if (!state.on) return;
    _lifecycle?.dispose();
    _lifecycle = null;
    _background = false;
    _forget();
    state = const SongClipState();
  }

  /// Looks again after a failure.
  void retry() {
    if (state.phase != SongClipPhase.failed) return;
    _forget();
    state = const SongClipState(phase: SongClipPhase.looking);
    _changed();
  }

  /// [viewer] shows the clip from now on, until it is [unwatch]ed.
  void watch(Object viewer) {
    if (_viewers.add(viewer) && state.on) scheduleMicrotask(_changed);
  }

  void unwatch(Object viewer) {
    if (_viewers.remove(viewer) && state.on) scheduleMicrotask(_tick);
  }

  void _inBackground(bool now) {
    if (_background == now) return;
    _background = now;
    if (now) {
      _tick();
    } else {
      unawaited(_comeBack());
    }
  }

  /// iOS closes the address the picture is read from while the app is away.
  Future<void> _comeBack() async {
    final clip = _clip;
    if (clip != null && !await _clips.reaches(clip)) {
      if (!ref.mounted || !identical(clip, _clip)) return;
      _forget();
      state = const SongClipState(phase: SongClipPhase.looking);
    }
    if (ref.mounted) _changed();
  }

  /// Another song, or another state of it: the clip of the last one goes at
  /// once, that of the new one comes when somebody looks.
  void _changed() {
    if (!ref.mounted || !state.on) return;
    final item = ref.read(currentMediaItemProvider).value;
    final id = ref.read(songClipAvailableProvider) ? item?.id : null;
    if (_song != null && _song != id) {
      _forget();
      state = const SongClipState(phase: SongClipPhase.looking);
    }
    if (id == null) {
      _start?.cancel();
      if (state.phase != SongClipPhase.none) {
        state = const SongClipState(phase: SongClipPhase.none);
      }
      return;
    }
    if (_song == id) {
      _tick();
      return;
    }
    if (state.phase != SongClipPhase.looking) {
      state = const SongClipState(phase: SongClipPhase.looking);
    }
    if (!_seen || ref.read(playbackLoadingProvider)) return;
    if (_startsFor == id && _start?.isActive == true) return;
    _start?.cancel();
    _startsFor = id;
    _start = Timer(_settles, () => unawaited(_open(id)));
  }

  Future<void> _open(String id) async {
    if (!ref.mounted || !state.on || !_seen || _song == id) return;
    if (ref.read(currentMediaItemProvider).value?.id != id) return;
    final request = ref.read(songClipRequestProvider)();
    // It is asked again when the song has loaded.
    if (request == null) return;
    _song = id;
    final generation = ++_generation;
    bool stopped() => !ref.mounted || generation != _generation;
    final clips = _clips;
    OpenSongClip? clip;
    ClipPicture? picture;
    try {
      final maxHeight = await _maxHeight();
      if (stopped()) return;
      clip = await clips.open(
        request,
        extensions: ref.read(songClipExtensionsProvider),
        maxHeight: maxHeight,
      );
      if (stopped()) {
        if (clip != null) unawaited(clips.close(clip));
        return;
      }
      if (clip == null) {
        state = const SongClipState(phase: SongClipPhase.none);
        return;
      }
      picture = ref.read(clipPictureProvider)(clip);
      await picture.open();
    } on Object catch (error) {
      if (clip != null) unawaited(clips.close(clip));
      unawaited(picture?.dispose());
      if (stopped()) return;
      _log.w('The clip cannot be shown: $error');
      state = const SongClipState(phase: SongClipPhase.failed);
      return;
    }
    if (stopped()) {
      unawaited(picture.dispose());
      unawaited(clips.close(clip));
      return;
    }
    _clip = clip;
    final sync = _sync = SongClipSync(map: clip.map, picture: picture);
    sync.shown.addListener(_show);
    picture.failed.addListener(_fail);
    state = SongClipState(
      phase: SongClipPhase.ready,
      title: clip.clip.title,
      picture: picture,
    );
    _tick();
  }

  Future<int> _maxHeight() async {
    final settings = ref.read(settingsProvider);
    final quality = await onMobileData()
        ? settings.streamQualityMobile
        : settings.streamQualityWifi;
    return switch (quality) {
      AppSettings.streamQualityBest => 1080,
      AppSettings.streamQualitySaver => 360,
      _ => 720,
    };
  }

  void _show() {
    final sync = _sync;
    if (sync == null || !ref.mounted) return;
    state = SongClipState(
      phase: state.phase,
      title: state.title,
      picture: state.picture,
      shown: sync.shown.value,
    );
  }

  void _fail() {
    if (_sync?.picture.failed.value != true || !ref.mounted) return;
    final song = _song;
    _forget();
    // It is not looked for again until the user asks or the song changes.
    _song = song;
    state = const SongClipState(phase: SongClipPhase.failed);
  }

  /// Compares the picture with the song now and, while both run, every now
  /// and then.
  void _tick() {
    final sync = _sync;
    if (sync == null || !ref.mounted) return;
    final seen = _seen;
    final playing = ref.read(playbackPlayingProvider);
    if (seen && playing) {
      _follow ??= Timer.periodic(_look, (_) => _tick());
    } else {
      _follow?.cancel();
      _follow = null;
    }
    if (seen) {
      unawaited(sync.follow(_moment).catchError(_lost));
    } else if (sync.picture.playing) {
      unawaited(sync.picture.pause().catchError(_lost));
    }
  }

  void _lost(Object error) => _log.w('The clip lost the song: $error');

  SongMoment _moment() {
    final now = ref.read(playbackStateProvider).value ?? PlaybackState();
    return (
      position: now.position,
      playing: now.playing && now.processingState == AudioProcessingState.ready,
      speed: now.speed,
    );
  }

  /// Lets go of the clip there is and of the one being looked for.
  void _forget() {
    _start?.cancel();
    _clips.cancel();
    _release();
  }

  void _release() {
    _generation++;
    _song = null;
    _follow?.cancel();
    _follow = null;
    final sync = _sync;
    final clip = _clip;
    _sync = null;
    _clip = null;
    if (sync != null) {
      sync.shown.removeListener(_show);
      sync.picture.failed.removeListener(_fail);
      sync.end();
      // The widgets that show it are built without it first.
      scheduleMicrotask(() => unawaited(sync.picture.dispose()));
    }
    if (clip != null) unawaited(_clips.close(clip));
  }
}
