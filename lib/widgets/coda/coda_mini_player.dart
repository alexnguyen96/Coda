part of '../mini_player.dart';

/// Coda's small player: a bar docked on the tabs, with play before the
/// centered names, the song's menu after them, and the progress along its
/// lower edge. It opens as a sheet that slides up, so it has no cover to
/// grow out of.
extension _CodaBar on _MiniPlayerBodyState {
  /// What the bar shows while [mediaItem] plays, without its gestures.
  Widget _codaRow(
    BuildContext context, {
    required MediaItem mediaItem,
    required CodaWash? wash,
    required bool playing,
    required bool loading,
    required bool remote,
    required VoidCallback onMenu,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final ink = wash?.ink ?? scheme.onSurface;
    // The controls are the accent, unless the cover colors the bar.
    final tint = wash?.ink ?? scheme.primary;
    final paper = context.isPaper;
    final kind = mediaKindOf(mediaItem);
    final controller = ref.read(musicPlayerControllerProvider);
    final names = QueuedTrackCrossfade(
      key: _titlesKey,
      trackKey: mediaItem.id,
      alignment: Alignment.center,
      clip: true,
      child: PlayerTrackSwipeTitles(
        current: mediaItem,
        builder: (item) => SizedBox(
          width: double.infinity,
          child: _codaNames(
            context,
            item,
            ink: ink,
            dim: wash?.dim ?? scheme.onSurfaceVariant,
            remote: remote,
            playing: playing && !paper,
          ),
        ),
      ),
    );
    return SizedBox(
      height: math.max(
        CodaTheme.miniPlayerHeight,
        MediaQuery.textScalerOf(context).scale(29) + 12,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Row(
            children: [
              SizedBox(
                width: 52,
                child: AppIconButton(
                  key: const ValueKey('mini-player-play-pause'),
                  color: tint,
                  iconSize: 21,
                  tooltip: playing
                      ? context.l10n.actionPause
                      : context.l10n.tooltipPlay,
                  icon: loading
                      ? const AppLoadingIndicator(size: 18, strokeWidth: 2)
                      : AppIcon(
                          playing
                              ? CupertinoIcons.pause_fill
                              : CupertinoIcons.play_fill,
                        ),
                  onPressed: loading
                      ? null
                      : () => controller.togglePlayPause(playing),
                ),
              ),
              Expanded(child: names),
              if (ref.watch(linkPhoneClientProvider) != null)
                LinkDevicesButton(color: tint),
              SizedBox(
                width: 52,
                child: AppIconButton(
                  key: const ValueKey('mini-player-menu'),
                  color: tint,
                  iconSize: 21,
                  tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
                  icon: const AppIcon(CupertinoIcons.ellipsis),
                  onPressed: onMenu,
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: CodaTheme.lineWidth(context),
              width: double.infinity,
              child: ColoredBox(color: CodaTheme.barLine(context)),
            ),
          ),
          // A station has no progress to show.
          if (!kind.isLive)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: paper ? 3 : 2,
              child: ExcludeSemantics(
                child: _CodaProgress(
                  duration: mediaItem.duration ?? Duration.zero,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _codaNames(
    BuildContext context,
    MediaItem item, {
    required Color ink,
    required Color dim,
    required bool remote,
    required bool playing,
  }) {
    final text = Theme.of(context).textTheme;
    final second = text.bodySmall?.copyWith(
      fontSize: 11,
      height: 1.25,
      letterSpacing: 0,
      color: dim,
    );
    final album = mediaKindOf(item) == MediaKind.song ? item.album ?? '' : '';
    final subtitle = remote
        ? ''
        : [
            playerSubtitle(context, ref, item),
            album,
          ].where((part) => part.trim().isNotEmpty).join(' \u2013 ');
    return RepaintBoundary(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          OverflowMarquee(
            resetKey: (item.id, item.title),
            maxCycles: 2,
            playing: playing,
            revealOverflowOnly: true,
            child: ExplicitTrackTitle(
              title: item.title,
              explicit: parseExplicitFlag(item.extras?['explicit']) == true,
              style: text.bodyMedium?.copyWith(
                fontSize: 13,
                height: 1.25,
                letterSpacing: -0.1,
                fontWeight: context.isPaper ? FontWeight.w700 : FontWeight.w500,
                color: ink,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (remote)
            LinkPlayingOnText(
              key: const ValueKey('mini-player-playing-on'),
              held: ref.watch(activeRemotePlaybackProvider),
              color: Theme.of(context).colorScheme.primary,
              style: second,
              glyphSize: 12,
            )
          else if (subtitle.isNotEmpty)
            OverflowMarquee(
              resetKey: (item.id, item.artist),
              maxCycles: 2,
              playing: playing,
              revealOverflowOnly: true,
              child: Text(
                subtitle,
                style: second,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  /// The bar on its own ground: the tab bar's, or the cover's colors with
  /// Keep Player Color.
  Widget _codaBar(
    BuildContext context, {
    required CodaWash? wash,
    required Widget child,
  }) => ValueListenableBuilder<bool>(
    valueListenable: _lifted,
    builder: (context, lifted, child) => Visibility(
      visible: !lifted,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      maintainInteractivity: true,
      child: child!,
    ),
    child: ColoredBox(
      key: _barKey,
      color: wash?.fill ?? Colors.transparent,
      child: child,
    ),
  );
}

class _CodaProgress extends ConsumerWidget {
  const _CodaProgress({required this.duration});

  final Duration duration;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paper = context.isPaper;
    // E-ink redraws visibly: the line steps along there.
    final position = TickerMode.valuesOf(context).enabled
        ? ref.watch(
            playbackPositionProvider.select(
              (position) => paper ? paperPosition(position) : position,
            ),
          )
        : ref.read(playbackPositionProvider);
    return Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: _MiniPlayerProgress._progressFor(position, duration),
        heightFactor: 1,
        child: ColoredBox(color: Theme.of(context).colorScheme.primary),
      ),
    );
  }
}

/// The player as it looks while a finger pulls it up: the artwork under the
/// status bar, over the cover's colors.
class _CodaDragPage extends ConsumerWidget {
  const _CodaDragPage({
    required this.artwork,
    required this.artUri,
    required this.title,
    required this.subtitle,
  });

  final Widget artwork;
  final String? artUri;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wash = watchCodaWash(context, ref);
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    final top = MediaQuery.paddingOf(context).top;
    // As the player lays its artwork out, without its exact measures.
    final band = math.min(size.width, (size.height - top) * 0.56);
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Stack(
        fit: StackFit.expand,
        children: [
          CodaPlayerBackdrop(artUri: artUri),
          Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                SizedBox(
                  height: band,
                  width: double.infinity,
                  child: ClipRect(child: artwork),
                ),
                const SizedBox(height: 52),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w500,
                    color: wash.ink,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(
                    fontSize: 15,
                    color: wash.dim,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
