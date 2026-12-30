import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/song_clip_provider.dart';
import 'package:mornye/services/lock_player_feed.dart';
import 'package:mornye/services/song_picture_in_picture.dart';
import 'package:mornye/widgets/player_clip_cover.dart';
import 'package:mornye/widgets/song_window.dart';

/// Shows the playing song while the app is in Android's small window. The app
/// itself stays under it as it was, at its own size, so nothing lays out for
/// a window of a few centimetres and it is there at once on the way back.
class SongPictureInPictureHost extends StatefulWidget {
  const SongPictureInPictureHost({
    super.key,
    this.pictureInPicture,
    required this.child,
  });

  /// For a test; else the app's own.
  final SongPictureInPicture? pictureInPicture;
  final Widget child;

  @override
  State<SongPictureInPictureHost> createState() =>
      _SongPictureInPictureHostState();
}

class _SongPictureInPictureHostState extends State<SongPictureInPictureHost> {
  /// How long the window may take to change its size, before or after Android
  /// says that it did.
  static const _change = Duration(milliseconds: 600);

  late final _pip = widget.pictureInPicture ?? SongPictureInPicture.instance;

  /// The app's own surroundings, kept while the small window shows.
  MediaQueryData? _own;
  MediaQueryData? _before;
  final _sinceSize = Stopwatch()..start();

  bool _small = false;
  Timer? _late;

  @override
  void initState() {
    super.initState();
    _pip.shown.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final now = MediaQuery.of(context);
    if (_small) {
      if (!_pip.shown.value && _isOwnSize(now.size)) _small = false;
      if (_small) return;
    }
    final own = _own;
    if (own == null || own.size != now.size) {
      _before = own;
      _sinceSize.reset();
    }
    _own = now;
  }

  @override
  void dispose() {
    _late?.cancel();
    _pip.shown.removeListener(_changed);
    super.dispose();
  }

  bool _isOwnSize(Size size) =>
      size.shortestSide >= (_own?.size.shortestSide ?? 0) * .9;

  void _changed() {
    _late?.cancel();
    if (_pip.shown.value) {
      if (_small) return;
      // The window may be small already when its word comes.
      final before = _before;
      setState(() {
        _small = true;
        if (before != null && _sinceSize.elapsed < _change) _own = before;
      });
    } else if (_small) {
      if (_isOwnSize(MediaQuery.sizeOf(context))) {
        _leave();
      } else {
        _late = Timer(_change, _leave);
      }
    }
  }

  void _leave() {
    if (!mounted || !_small) return;
    setState(() {
      _small = false;
      _own = MediaQuery.of(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final own = _small ? _own : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: _small,
          child: TickerMode(
            enabled: !_small,
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: own?.size.width,
              maxWidth: own?.size.width,
              minHeight: own?.size.height,
              maxHeight: own?.size.height,
              child: MediaQuery(
                data: own ?? MediaQuery.of(context),
                child: widget.child,
              ),
            ),
          ),
        ),
        if (_small) _Window(feed: _pip.feed),
      ],
    );
  }
}

/// The song's music video while videos are switched on, else the song.
class _Window extends ConsumerStatefulWidget {
  const _Window({required this.feed});

  final LockPlayerFeed feed;

  @override
  ConsumerState<_Window> createState() => _WindowState();
}

class _WindowState extends ConsumerState<_Window> with ClipViewer {
  @override
  Widget build(BuildContext context) {
    final clip = ref.watch(songClipProvider);
    return Stack(
      fit: StackFit.expand,
      children: [
        SongWindow(feed: widget.feed),
        if (clip.picture case final picture? when clip.shown)
          ClipPictureView(picture: picture),
      ],
    );
  }
}
