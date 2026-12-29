part of '../player_playback_controls.dart';

/// What stands under Coda's artwork: the elapsed and the remaining time at
/// the ends, and between them what the song's format, speed, AutoMix and
/// sleep timer have to say.
class CodaPlayerClocks extends ConsumerWidget {
  const CodaPlayerClocks({
    super.key,
    required this.mediaId,
    required this.duration,
    required this.seekPreview,
    required this.colorScheme,
    required this.metadata,
    required this.kind,
  });

  final String mediaId;
  final Duration duration;
  final PlaybackSeekPreview seekPreview;
  final ColorScheme colorScheme;
  final PlayerMetadataController metadata;
  final MediaKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spoken = kind.isSpoken;
    final sleeping =
        sleepFlowerLayout(context) && ref.watch(playerPausedBySleepProvider)
        ? SleepPausedBadge(colorScheme: colorScheme, height: 28)
        : null;
    if (kind.isLive) {
      return SizedBox(
        height: 28,
        child: Center(
          child:
              sleeping ?? PlayerLiveMark(color: colorScheme.onSurfaceVariant),
        ),
      );
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: playerTimelineClocks(
          mediaId: mediaId,
          duration: duration,
          seekPreview: seekPreview,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 11.5,
            letterSpacing: 0,
            color: colorScheme.onSurfaceVariant,
          ),
          mornye: true,
          plain: true,
          spoken: spoken,
          center: spoken
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PlayerSpeedChip(colorScheme: colorScheme),
                    ?sleeping,
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    sleeping ??
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: _QualityBadge(
                                metadata: metadata,
                                colorScheme: colorScheme,
                                plain: true,
                              ),
                            ),
                            PlaybackTempoBadge(colorScheme: colorScheme),
                          ],
                        ),
                    const AutoMixStatusBadge(),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Coda's transport: shuffle and repeat stand at the ends of the row, with
/// previous, play and next between them. A station has its star and the
/// sleep timer there, and talk its chapters.
class CodaPlayerTransport extends ConsumerWidget {
  const CodaPlayerTransport({
    super.key,
    required this.mediaItem,
    required this.colorScheme,
    required this.kind,
    this.modes = true,
  });

  final MediaItem mediaItem;
  final ColorScheme colorScheme;
  final MediaKind kind;

  /// Whether shuffle and repeat stand beside the transport. They fade away
  /// while the queue shows its own.
  final bool modes;

  static const double height = 60;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(musicPlayerControllerProvider);
    final playing = ref.watch(playbackPlayingProvider);
    final l10n = context.l10n;
    final spoken = kind.isSpoken;
    final chapters = spoken && ref.watch(playerChaptersProvider).isNotEmpty;
    final skip = spoken ? watchSkipSeconds(ref) : null;
    final previous = playerPreviousTooltip(l10n, kind, chapters: chapters);
    final next = playerNextTooltip(l10n, kind, chapters: chapters);
    final ink = colorScheme.onSurface.withValues(
      alpha: context.isPaper ? 1 : 0.9,
    );
    MornyePlaybackButton small(
      String key,
      IconData icon,
      String tooltip,
      VoidCallback onPressed,
    ) => MornyePlaybackButton(
      key: ValueKey(key),
      icon: icon,
      color: ink,
      iconSize: 22,
      padding: const EdgeInsets.all(11),
      tooltip: tooltip,
      onPressed: onPressed,
    );
    final fade = AppMotion.effects(
      context,
      const AppMotionSpec(Duration.zero, Curves.linear),
      mornye: MornyeMotion.effects,
    );
    Widget mode(PlayerPlaybackMode mode) => IgnorePointer(
      ignoring: !modes,
      child: ExcludeSemantics(
        excluding: !modes,
        child: ExcludeFocus(
          excluding: !modes,
          child: AnimatedOpacity(
            opacity: modes ? 1 : 0,
            duration: fade.duration,
            curve: fade.curve,
            child: CodaModeButton(mode: mode, colorScheme: colorScheme),
          ),
        ),
      ),
    );
    final children = <Widget>[
      if (spoken)
        small(
          'transport-previous',
          CupertinoIcons.backward_fill,
          previous,
          controller.previous,
        )
      else if (kind.isLive)
        PlayerStationFavoriteButton(
          mediaItem: mediaItem,
          color: colorScheme.primary,
        )
      else
        mode(PlayerPlaybackMode.shuffle),
      MornyePlaybackButton(
        key: ValueKey(skip == null ? 'transport-previous' : 'transport-back'),
        icon: skip == null
            ? CupertinoIcons.backward_fill
            : SkipSecondsIcon.cupertinoGlyph(skip.back, forward: false),
        color: ink,
        iconSize: 34,
        padding: const EdgeInsets.all(8),
        tooltip: skip == null ? previous : l10n.playerSkipBack(skip.back),
        onPressed: skip == null ? controller.previous : controller.skipBack,
      ),
      MornyePlaybackButton(
        key: const ValueKey('transport-play'),
        icon: playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
        tooltip: playing ? l10n.actionPause : l10n.tooltipPlay,
        color: ink,
        iconSize: playing ? 44 : 40,
        // The glyphs differ in size; the target and the row do not.
        padding: EdgeInsets.all((height - (playing ? 44 : 40)) / 2),
        loading: ref.watch(playbackLoadingProvider),
        onPressed: () => controller.togglePlayPause(playing),
      ),
      MornyePlaybackButton(
        key: ValueKey(skip == null ? 'transport-next' : 'transport-forward'),
        icon: skip == null
            ? CupertinoIcons.forward_fill
            : SkipSecondsIcon.cupertinoGlyph(skip.forward, forward: true),
        color: ink,
        iconSize: 34,
        padding: const EdgeInsets.all(8),
        tooltip: skip == null ? next : l10n.playerSkipForward(skip.forward),
        onPressed: skip == null ? controller.next : controller.skipForward,
      ),
      if (spoken)
        small(
          'transport-next',
          CupertinoIcons.forward_fill,
          next,
          controller.next,
        )
      else if (kind.isLive)
        PlayerSleepButton(
          colorScheme: colorScheme,
          mornyeColor: colorScheme.onSurface,
        )
      else
        mode(PlayerPlaybackMode.repeat),
    ];
    // Media controls keep their order in right-to-left languages.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: CodaPlacedRow(
        height: height,
        centers: _centers,
        children: children,
      ),
    );
  }

  /// Where the iOS 9 player has its five buttons on a 320 point screen.
  static const _centers = [22 / 320, 92 / 320, 160 / 320, 229 / 320, 297 / 320];
}

/// Shuffle or repeat as iOS 9 draws them.
class CodaModeButton extends ConsumerWidget {
  const CodaModeButton({
    super.key,
    required this.mode,
    required this.colorScheme,
  });

  final PlayerPlaybackMode mode;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:selected, :icon, :tooltip, :onPressed) = watchPlaybackMode(
      context,
      ref,
      mode,
    );
    return CodaGlyphButton(
      glyph: mode == PlayerPlaybackMode.shuffle
          ? CodaGlyph.shuffle
          : icon == Icons.repeat_one
          ? CodaGlyph.repeatOne
          : CodaGlyph.repeat,
      selected: selected,
      tooltip: tooltip,
      onPressed: onPressed,
      colorScheme: colorScheme,
    );
  }
}
