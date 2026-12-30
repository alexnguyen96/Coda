import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/song_clip_provider.dart';
import 'package:mornye/screens/song_clip_screen.dart';
import 'package:mornye/services/song_clip_picture.dart';
import 'package:mornye/widgets/app_icon.dart';

/// Shows a song's music video over its cover while videos are switched on.
/// The cover stays under it for the moments the video has no picture for.
class PlayerClipCover extends ConsumerStatefulWidget {
  const PlayerClipCover({
    super.key,
    required this.child,
    this.opensFullScreen = true,
  });

  final Widget child;

  /// Whether a button on the video opens it full screen.
  final bool opensFullScreen;

  @override
  ConsumerState<PlayerClipCover> createState() => _PlayerClipCoverState();
}

class _PlayerClipCoverState extends ConsumerState<PlayerClipCover>
    with ClipViewer {
  @override
  Widget build(BuildContext context) {
    final clip = ref.watch(songClipProvider);
    final picture = clip.picture;
    final fade = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 300);
    return Stack(
      fit: StackFit.expand,
      children: [
        // An animated cover rests under the video.
        TickerMode(
          enabled: !clip.shown && TickerMode.valuesOf(context).enabled,
          child: widget.child,
        ),
        if (picture != null)
          IgnorePointer(
            ignoring: !clip.shown,
            child: ExcludeSemantics(
              excluding: !clip.shown,
              child: AnimatedOpacity(
                opacity: clip.shown ? 1 : 0,
                duration: fade,
                child: ClipPictureView(
                  picture: picture,
                  onFullScreen: widget.opensFullScreen
                      ? () => unawaited(openSongClip(context, ref))
                      : null,
                ),
              ),
            ),
          ),
        if (clip.on && picture == null)
          Align(
            alignment: Alignment.bottomCenter,
            child: _ClipNote(
              key: ValueKey(clip.phase),
              phase: clip.phase,
              onRetry: () => ref.read(songClipProvider.notifier).retry(),
            ),
          ),
      ],
    );
  }
}

/// Counts a widget among those that show the clip, while it can be seen.
mixin ClipViewer<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  late final _clips = ref.read(songClipProvider.notifier);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled) {
      _clips.watch(this);
    } else {
      _clips.unwatch(this);
    }
  }

  @override
  void dispose() {
    _clips.unwatch(this);
    super.dispose();
  }
}

/// The whole picture on black, whatever the shape of its place.
class ClipPictureView extends StatelessWidget {
  const ClipPictureView({super.key, required this.picture, this.onFullScreen});

  final ClipPicture picture;
  final VoidCallback? onFullScreen;

  @override
  Widget build(BuildContext context) {
    final ratio = picture.aspectRatio;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: ratio.isFinite && ratio > 0 ? ratio : 16 / 9,
          child: Stack(
            fit: StackFit.expand,
            children: [
              picture.view,
              if (onFullScreen case final open?)
                Align(
                  alignment: AlignmentDirectional.bottomEnd,
                  child: _FullScreenButton(onPressed: open),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FullScreenButton extends StatelessWidget {
  const _FullScreenButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.musicVideoFullScreen,
    child: GestureDetector(
      key: const ValueKey('player-clip-full-screen'),
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: const Padding(
        padding: EdgeInsets.all(8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Color(0x80000000),
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(
            dimension: 36,
            child: AppIcon(Icons.fullscreen, size: 22, color: Colors.white),
          ),
        ),
      ),
    ),
  );
}

/// Says that the video is looked for, or why there is none. The answer that
/// there is none leaves after a while.
class _ClipNote extends StatefulWidget {
  const _ClipNote({super.key, required this.phase, required this.onRetry});

  final SongClipPhase phase;
  final VoidCallback onRetry;

  @override
  State<_ClipNote> createState() => _ClipNoteState();
}

class _ClipNoteState extends State<_ClipNote> {
  Timer? _leaves;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    if (widget.phase == SongClipPhase.none) {
      _leaves = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _gone = true);
      });
    }
  }

  @override
  void dispose() {
    _leaves?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_gone) return const SizedBox.shrink();
    final l10n = context.l10n;
    final failed = widget.phase == SongClipPhase.failed;
    final text = switch (widget.phase) {
      SongClipPhase.none => l10n.musicVideoNone,
      SongClipPhase.failed => l10n.musicVideoFailed,
      _ => l10n.musicVideoLooking,
    };
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Semantics(
        button: failed,
        liveRegion: true,
        child: GestureDetector(
          onTap: failed ? widget.onRetry : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xA6000000),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  height: 1.25,
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
