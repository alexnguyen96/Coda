import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/song_clip_provider.dart';
import 'package:mornye/services/app_orientation.dart';
import 'package:mornye/services/app_status_bar.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/lyrics_screen_awake.dart';
import 'package:mornye/widgets/playback_seek_slider.dart';
import 'package:mornye/widgets/player_clip_cover.dart';

/// Opens the music video of the song playing over the whole screen. A wide
/// one turns a phone on its side.
Future<void> openSongClip(BuildContext context, WidgetRef ref) {
  final ratio = ref.read(songClipProvider).picture?.aspectRatio ?? 16 / 9;
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      settings: RouteSettings(name: ratio >= 1 ? songClipRouteName : null),
      pageBuilder: (_, _, _) => const SongClipScreen(),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// The video of whatever song plays, from side to side, with the player's
/// controls over it for a moment after a tap.
class SongClipScreen extends ConsumerStatefulWidget {
  const SongClipScreen({super.key});

  @override
  ConsumerState<SongClipScreen> createState() => _SongClipScreenState();
}

class _SongClipScreenState extends ConsumerState<SongClipScreen>
    with ClipViewer {
  static const _controlsStay = Duration(seconds: 4);

  bool _controls = true;
  Timer? _hides;

  @override
  void initState() {
    super.initState();
    AppStatusBar.hold();
    _hideLater();
  }

  @override
  void dispose() {
    _hides?.cancel();
    AppStatusBar.release();
    super.dispose();
  }

  void _hideLater() {
    _hides?.cancel();
    _hides = Timer(_controlsStay, () {
      if (mounted) setState(() => _controls = false);
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) {
      _hideLater();
    } else {
      _hides?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final clip = ref.watch(songClipProvider);
    final item = ref.watch(currentMediaItemProvider).value;
    final picture = clip.picture;
    // Someone who reads the screen by voice cannot find controls that hide.
    final controls =
        _controls || !clip.shown || MediaQuery.accessibleNavigationOf(context);
    final fade = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return Theme(
      data: MornyeTheme.fromContext(context, brightness: Brightness.dark),
      child: LyricsScreenAwake(
        visible: clip.shown,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                key: const ValueKey('song-clip-picture'),
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _toggleControls,
                child: picture != null && clip.shown
                    ? ClipPictureView(picture: picture)
                    : const SizedBox.expand(),
              ),
              IgnorePointer(
                ignoring: !controls,
                child: AnimatedOpacity(
                  opacity: controls ? 1 : 0,
                  duration: fade,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (_) => _hideLater(),
                    child: _ClipControls(
                      title: item?.title ?? '',
                      artist: item?.artist ?? '',
                      mediaId: item?.id,
                      duration: item?.duration ?? Duration.zero,
                      note: switch (clip.phase) {
                        SongClipPhase.looking => context.l10n.musicVideoLooking,
                        SongClipPhase.failed => context.l10n.musicVideoFailed,
                        SongClipPhase.off ||
                        SongClipPhase.none => context.l10n.musicVideoNone,
                        SongClipPhase.ready => null,
                      },
                      onNote: clip.phase == SongClipPhase.failed
                          ? ref.read(songClipProvider.notifier).retry
                          : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ClipControls extends ConsumerWidget {
  const _ClipControls({
    required this.title,
    required this.artist,
    required this.mediaId,
    required this.duration,
    required this.note,
    required this.onNote,
  });

  final String title;
  final String artist;
  final String? mediaId;
  final Duration duration;

  /// Why there is no picture.
  final String? note;

  /// Looks for it again.
  final VoidCallback? onNote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final playing = ref.watch(playbackPlayingProvider);
    final player = ref.read(musicPlayerControllerProvider);
    Widget button(
      IconData icon,
      String label,
      Future<void> Function() run, {
      double size = 32,
    }) => AppIconButton(
      tooltip: label,
      iconSize: size,
      padding: const EdgeInsets.all(12),
      icon: AppIcon(icon, color: Colors.white),
      onPressed: () => unawaited(run()),
    );
    const shade = Color(0x99000000);
    const clear = Color(0x00000000);
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0, .3, .6, 1],
          colors: [shade, clear, clear, shade],
        ),
      ),
      child: SafeArea(
        minimum: const EdgeInsets.all(8),
        child: Column(
          children: [
            Row(
              children: [
                AppIconButton(
                  tooltip: l10n.dialogClose,
                  icon: const AppIcon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (artist.isNotEmpty)
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xB3FFFFFF),
                            fontSize: 14,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (note case final note?)
              Expanded(
                child: Center(
                  child: Semantics(
                    button: onNote != null,
                    liveRegion: true,
                    child: GestureDetector(
                      onTap: onNote,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          note,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else
              const Spacer(),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              textDirection: TextDirection.ltr,
              children: [
                button(
                  Icons.skip_previous,
                  l10n.nowPlayingPreviousTrack,
                  player.previous,
                ),
                const SizedBox(width: 16),
                button(
                  playing ? Icons.pause : Icons.play_arrow,
                  playing ? l10n.actionPause : l10n.tooltipPlay,
                  () => player.togglePlayPause(playing),
                  size: 48,
                ),
                const SizedBox(width: 16),
                button(Icons.skip_next, l10n.nowPlayingNextTrack, player.next),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: playerSeekSlider(mediaId: mediaId, duration: duration),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
