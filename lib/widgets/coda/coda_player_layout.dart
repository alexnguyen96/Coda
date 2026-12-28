import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/runtime_profile_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/theme/coda_cover_wash.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/playback_seek_preview.dart';
import 'package:mornye/widgets/coda/coda_scrubber.dart';
import 'package:mornye/widgets/coda/coda_status_strip.dart';
import 'package:mornye/widgets/mornye_player_background.dart'
    show mornyePlayerPanelMotion;
import 'package:mornye/widgets/mornye_player_queue.dart';
import 'package:mornye/widgets/overflow_marquee.dart';
import 'package:mornye/widgets/playback_seek_slider.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/player_gesture_regions.dart';
import 'package:mornye/widgets/player_kinds/player_kind_state.dart';
import 'package:mornye/widgets/player_kinds/player_kind_widgets.dart';
import 'package:mornye/widgets/player_lyric_preview.dart';
import 'package:mornye/widgets/player_lyrics_controls.dart';
import 'package:mornye/widgets/player_metadata_title.dart';
import 'package:mornye/widgets/player_playback_controls.dart';
import 'package:mornye/widgets/player_track_swipe.dart';
import 'package:mornye/widgets/player_volume_control.dart';

/// The iOS 9 player: the artwork from side to side at the top, the scrubber
/// on its lower edge, the names under it, the transport between shuffle and
/// repeat, the volume, and a row of three buttons.
///
/// It fills the room its parent gives it, which ends at the status bar.
class CodaPlayerLayout extends ConsumerWidget {
  const CodaPlayerLayout({
    super.key,
    required this.mediaItem,
    required this.metadata,
    required this.seekPreview,
    required this.colorScheme,
    required this.page,
    required this.landscape,
    required this.artwork,
    required this.expandedArtworkKey,
    required this.compactArtworkKey,
    required this.lyrics,
    required this.lyricsOptions,
    required this.controlsHidden,
    required this.coverFills,
    required this.coverBar,
    required this.footer,
    required this.onCoverTap,
    required this.onPageChanged,
    required this.onMinimize,
    required this.onTrackNavigation,
  });

  final MediaItem mediaItem;
  final PlayerMetadataController metadata;
  final PlaybackSeekPreview seekPreview;
  final ColorScheme colorScheme;

  /// 0 is the player, 1 the lyrics or transcript and 2 Up Next.
  final int page;

  /// The artwork stands beside the controls.
  final bool landscape;

  /// The large artwork, which may be an animated cover.
  final Widget artwork;
  final GlobalKey expandedArtworkKey;
  final GlobalKey compactArtworkKey;
  final Widget lyrics;
  final Widget? lyricsOptions;

  /// The lyrics page put its controls away while nothing touches it.
  final bool controlsHidden;

  /// An animated cover fills the player and [coverBar] stands in for the
  /// controls.
  final bool coverFills;
  final Widget coverBar;

  /// The row with the menu, the output and the queue.
  final Widget footer;
  final VoidCallback? onCoverTap;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onMinimize;
  final Future<void> Function(BuildContext, MediaItem) onTrackNavigation;

  static const _compactHeader = 64.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(musicPlayerControllerProvider);
    final (:volume, :coverSize, :snippet) = ref.watch(
      settingsProvider.select(
        (s) => (
          volume: s.playerShowVolume,
          coverSize: s.playerCoverSize,
          snippet: s.playerShowLyricSnippet,
        ),
      ),
    );
    final kind = mediaKindOf(mediaItem);
    final body = LayoutBuilder(
      builder: (context, box) {
        final scale = (MediaQuery.textScalerOf(context).scale(17) / 17).clamp(
          1.0,
          3.0,
        );
        // What the names and controls need under the artwork.
        final names =
            50.0 * scale + (snippet || kind.isSpoken ? 26 * scale : 0);
        final needed =
            30 * scale +
            names +
            CodaPlayerTransport.height +
            (volume ? 40 : 0) +
            16;
        return landscape
            ? _landscape(context, box, coverSize: coverSize, volume: volume)
            : _portrait(
                context,
                box,
                needed: needed,
                coverSize: coverSize,
                volume: volume,
              );
      },
    );
    return PlayerTrackSwipe(
      queue: ref.watch(playQueueProvider).value ?? const <MediaItem>[],
      currentIndex: ref.watch(currentQueueIndexProvider),
      onSelected: (item) async {
        final latest = ref.read(playQueueProvider).value ?? const <MediaItem>[];
        final index = latest.indexWhere((entry) => identical(entry, item));
        if (index >= 0) await controller.jumpTo(index);
      },
      child: body,
    );
  }

  Widget _portrait(
    BuildContext context,
    BoxConstraints box, {
    required double needed,
    required double coverSize,
    required bool volume,
  }) => Column(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Too low for the artwork over the controls: the page scrolls.
            final height = math.max(
              constraints.maxHeight,
              page == 0 ? needed + 140 : 0.0,
            );
            final stage = SizedBox(
              height: height,
              child: _stage(
                context,
                Size(constraints.maxWidth, height),
                needed: needed,
                coverSize: coverSize,
                volume: volume,
              ),
            );
            return height > constraints.maxHeight
                ? SingleChildScrollView(child: stage)
                : stage;
          },
        ),
      ),
      PlayerLyricsControlsCollapse(
        hidden: (page == 1 && controlsHidden) || coverFills,
        child: footer,
      ),
    ],
  );

  Widget _stage(
    BuildContext context,
    Size size, {
    required double needed,
    required double coverSize,
    required bool volume,
  }) {
    final motion = mornyePlayerPanelMotion(context);
    final band = math.min(size.width, size.height - needed);
    // Nearly square, the artwork fills the band and loses a sliver. A lower
    // band shows all of it in the middle.
    final fills = band >= size.width * 0.8 && coverSize >= 1;
    final side = math.max(0.0, band * math.min(1.0, coverSize));
    final expandedRect = coverFills
        ? Offset.zero & size
        : fills
        ? Rect.fromLTWH(0, 0, size.width, band)
        : Rect.fromLTWH((size.width - side) / 2, (band - side) / 2, side, side);
    const compactRect = Rect.fromLTWH(CodaTheme.pageInset, 8, 48, 48);
    final open = page == 0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (!open)
          Positioned.fill(
            top: _compactHeader,
            child: _panel(context, volume: volume, stageHeight: size.height),
          ),
        if (!open)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: _compactHeader,
            child: _CompactHeader(
              mediaItem: mediaItem,
              metadata: metadata,
              colorScheme: colorScheme,
              onMinimize: onMinimize,
              onTrackNavigation: onTrackNavigation,
            ),
          ),
        if (open && !coverFills)
          Positioned(
            top: band + CodaScrubber.barHeight,
            left: 0,
            right: 0,
            bottom: 0,
            child: _controls(context, volume: volume),
          ),
        AnimatedPositioned.fromRect(
          duration: motion.duration,
          curve: motion.curve,
          rect: open ? expandedRect : compactRect,
          child: open
              ? _expandedArtwork(context)
              : Semantics(
                  button: true,
                  label: context.l10n.nowPlayingTabPlayer,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onPageChanged(0),
                    child: PlayerArtworkDragRegion(
                      child: PlayerTransitionArtwork(
                        artworkKey: compactArtworkKey,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: PlayerArtwork(
                            artUri: mediaItem.artUri?.toString(),
                            colorScheme: colorScheme,
                            cacheWidth: PlayerArtwork.transitionCacheWidth(
                              context,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        if (open && coverFills) Positioned.fill(child: coverBar),
        if (open && !coverFills) ...[
          // The line sits on the artwork's lower edge.
          if (!mediaKindOf(mediaItem).isLive)
            Positioned(
              top: band - CodaScrubber.height / 2,
              left: 0,
              right: 0,
              height: CodaScrubber.height,
              child: _scrubber(),
            ),
          PositionedDirectional(
            top: 0,
            start: 0,
            child: _MinimizeButton(onPressed: onMinimize, overArtwork: fills),
          ),
        ],
      ],
    );
  }

  Widget _scrubber() => Directionality(
    textDirection: TextDirection.ltr,
    child: RepaintBoundary(
      child: playerSeekSlider(
        mediaId: mediaItem.id,
        duration: mediaItem.duration ?? Duration.zero,
        preview: seekPreview,
        needle: true,
      ),
    ),
  );

  Widget _expandedArtwork(BuildContext context) {
    final tap = onCoverTap;
    final live = mediaKindOf(mediaItem).isLive;
    return PlayerArtworkDragRegion(
      child: Semantics(
        button: tap != null || !live,
        label: tap != null
            ? context.l10n.nowPlayingHideControls
            : live
            ? null
            : mediaKindOf(mediaItem).isSpoken
            ? context.l10n.nowPlayingTranscript
            : context.l10n.nowPlayingTabLyrics,
        child: GestureDetector(
          key: const ValueKey('coda-player-artwork'),
          behavior: HitTestBehavior.opaque,
          onTap: tap ?? (live ? null : () => onPageChanged(1)),
          child: PlayerTransitionArtwork(
            artworkKey: expandedArtworkKey,
            child: SizedBox.expand(child: ClipRect(child: artwork)),
          ),
        ),
      ),
    );
  }

  Widget _clocks() => RepaintBoundary(
    child: CodaPlayerClocks(
      mediaId: mediaItem.id,
      duration: mediaItem.duration ?? Duration.zero,
      seekPreview: seekPreview,
      colorScheme: colorScheme,
      metadata: metadata,
      kind: mediaKindOf(mediaItem),
    ),
  );

  Widget _transport() => CodaPlayerTransport(
    mediaItem: mediaItem,
    colorScheme: colorScheme,
    kind: mediaKindOf(mediaItem),
  );

  /// The player page's column: spare height spreads between its rows.
  Widget _controls(BuildContext context, {required bool volume}) =>
      LayoutBuilder(
        builder: (context, box) => Column(
          children: [
            _clocks(),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: _Names(
                      mediaItem: mediaItem,
                      metadata: metadata,
                      seekPreview: seekPreview,
                      colorScheme: colorScheme,
                      grow: math
                          .min(box.maxWidth / 320, box.maxHeight / 200)
                          .clamp(1.0, 1.25),
                      onLyrics: () => onPageChanged(1),
                      onTrackNavigation: onTrackNavigation,
                    ),
                  ),
                  _transport(),
                  if (volume)
                    PlayerVolumeControl(foreground: colorScheme.onSurface),
                ],
              ),
            ),
          ],
        ),
      );

  /// The lyrics or the queue over the transport.
  Widget _panel(
    BuildContext context, {
    required bool volume,
    required double stageHeight,
  }) => Column(
    children: [
      const _Hairline(),
      Expanded(child: _panelContent(context)),
      PlayerLyricsControlsCollapse(
        hidden: page == 1 && controlsHidden,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _Hairline(),
            if (!mediaKindOf(mediaItem).isLive)
              SizedBox(height: 28, child: _LowScrubber(child: _scrubber())),
            _clocks(),
            _transport(),
            if (volume && stageHeight >= 560)
              PlayerVolumeControl(foreground: colorScheme.onSurface),
          ],
        ),
      ),
    ],
  );

  Widget _panelContent(BuildContext context) => page == 2
      ? Padding(
          key: const ValueKey('coda-queue'),
          padding: const EdgeInsets.only(top: 12),
          child: MornyePlayerQueue(
            colorScheme: colorScheme,
            foreground: colorScheme.onSurface,
          ),
        )
      : Stack(
          key: const ValueKey('coda-lyrics'),
          fit: StackFit.expand,
          children: [
            ClipRect(child: lyrics),
            if (lyricsOptions case final options?)
              PositionedDirectional(
                end: CodaTheme.pageInset,
                bottom: 8,
                child: PlayerLyricsControlsVisibility(
                  hidden: controlsHidden,
                  child: options,
                ),
              ),
          ],
        );

  /// A phone on its side or a wide window: the artwork at one side, and the
  /// names, the controls or a panel at the other.
  Widget _landscape(
    BuildContext context,
    BoxConstraints box, {
    required double coverSize,
    required bool volume,
  }) {
    final side = math.min(box.maxHeight, box.maxWidth * 0.5);
    final open = page == 0;
    return Row(
      children: [
        SizedBox(
          width: side,
          height: box.maxHeight,
          child: Stack(
            children: [
              Center(
                child: SizedBox.square(
                  dimension: side * coverSize.clamp(0.4, 1.0),
                  child: _expandedArtwork(context),
                ),
              ),
              PositionedDirectional(
                top: 0,
                start: 0,
                child: _MinimizeButton(
                  onPressed: onMinimize,
                  overArtwork: side >= box.maxHeight - 1,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Column(
            children: [
              Expanded(
                child: open
                    ? LayoutBuilder(
                        builder: (context, constraints) {
                          final column = Column(
                            children: [
                              if (!mediaKindOf(mediaItem).isLive)
                                SizedBox(
                                  height: 28,
                                  child: _LowScrubber(child: _scrubber()),
                                )
                              else
                                const SizedBox(height: 16),
                              Expanded(
                                child: _controls(context, volume: volume),
                              ),
                            ],
                          );
                          final needed =
                              28.0 +
                              26 +
                              CodaPlayerTransport.height +
                              (volume ? 40 : 0) +
                              MediaQuery.textScalerOf(context).scale(80);
                          return constraints.maxHeight >= needed
                              ? column
                              : SingleChildScrollView(
                                  child: SizedBox(
                                    height: needed,
                                    child: column,
                                  ),
                                );
                        },
                      )
                    : _panelContent(context),
              ),
              footer,
            ],
          ),
        ),
      ],
    );
  }
}

/// A scrubber with no artwork above it hangs from the line over it.
class _LowScrubber extends StatelessWidget {
  const _LowScrubber({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: OverflowBox(
      maxHeight: CodaScrubber.height,
      minHeight: CodaScrubber.height,
      child: child,
    ),
  );
}

class _Hairline extends StatelessWidget {
  const _Hairline();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: CodaTheme.lineWidth(context),
    width: double.infinity,
    child: ColoredBox(color: CodaTheme.barLine(context)),
  );
}

class _MinimizeButton extends StatelessWidget {
  const _MinimizeButton({required this.onPressed, required this.overArtwork});

  final VoidCallback onPressed;
  final bool overArtwork;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    return IconButton(
      key: const ValueKey('now-playing-minimize'),
      tooltip: context.l10n.nowPlayingMinimize,
      onPressed: onPressed,
      icon: Container(
        width: 25,
        height: 25,
        padding: const EdgeInsets.only(top: 1.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: paper ? Border.all(color: scheme.onSurface) : null,
          color: !overArtwork
              ? null
              : paper
              ? Colors.white
              : scheme.brightness == Brightness.dark
              ? const Color(0xb8202024)
              : const Color(0xb8ececf0),
        ),
        child: Icon(
          CupertinoIcons.chevron_down,
          size: 15,
          color: scheme.onSurface.withValues(alpha: paper ? 1 : 0.7),
        ),
      ),
    );
  }
}

/// The song's name over its artist and album, both centered.
class _Names extends StatelessWidget {
  const _Names({
    required this.mediaItem,
    required this.metadata,
    required this.seekPreview,
    required this.colorScheme,
    required this.grow,
    required this.onLyrics,
    required this.onTrackNavigation,
  });

  final MediaItem mediaItem;
  final PlayerMetadataController metadata;
  final PlaybackSeekPreview seekPreview;
  final ColorScheme colorScheme;

  /// How much larger than on iOS 9's 320 points the type is.
  final double grow;
  final VoidCallback onLyrics;
  final Future<void> Function(BuildContext, MediaItem) onTrackNavigation;

  @override
  Widget build(BuildContext context) {
    final kind = mediaKindOf(mediaItem);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PlayerTrackSwipeTitles(
          current: mediaItem,
          builder: (item) => Builder(
            builder: (titleContext) => InkWell(
              onTap: _codaLeadsNowhere(item)
                  ? null
                  : () => onTrackNavigation(titleContext, item),
              child: _TitleLines(
                item: item,
                metadata: metadata,
                colorScheme: colorScheme,
                grow: grow,
              ),
            ),
          ),
        ),
        if (kind.isSong)
          PlayerLyricPreview(
            metadata: metadata,
            seekPreview: seekPreview,
            colorScheme: colorScheme,
            onTap: onLyrics,
          )
        else
          PlayerSpokenDetails(kind: kind, color: colorScheme.onSurfaceVariant),
      ],
    );
  }
}

/// A station's second line is what is on air, with nowhere to go.
bool _codaLeadsNowhere(MediaItem item) =>
    mediaKindOf(item).isLive ||
    (item.artist ?? '').trim().isEmpty && (item.album ?? '').trim().isEmpty;

class _TitleLines extends ConsumerWidget {
  const _TitleLines({
    required this.item,
    required this.metadata,
    required this.colorScheme,
    this.grow = 1,
    this.compact = false,
  });

  final MediaItem item;
  final PlayerMetadataController metadata;
  final ColorScheme colorScheme;
  final double grow;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playbackPlayingProvider);
    final text = Theme.of(context).textTheme;
    final album = (item.album ?? '').trim();
    final artist = playerSubtitle(context, ref, item);
    final second = [
      artist,
      if (!compact && mediaKindOf(item).isSong) album,
    ].where((part) => part.trim().isNotEmpty).join(' \u2013 ');
    Widget line(Object key, Widget child) => OverflowMarquee(
      resetKey: key,
      playing: playing && !context.isPaper,
      child: child,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: compact
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        line(
          (item.id, item.title),
          PlayerMetadataTitle(
            mediaItem: item,
            metadata: metadata,
            maxLines: 1,
            style: text.bodyLarge!.copyWith(
              fontSize: compact ? 16 : 17.5 * grow,
              height: 1.25,
              letterSpacing: -0.2,
              fontWeight: context.isPaper || compact
                  ? FontWeight.w600
                  : FontWeight.w500,
              color: colorScheme.onSurface,
            ),
          ),
        ),
        line(
          (item.id, second),
          Text(
            second,
            maxLines: 1,
            style: text.bodyLarge!.copyWith(
              fontSize: compact ? 13 : 12.5 * grow,
              height: 1.3,
              letterSpacing: 0,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// The names beside the small cover of the lyrics and queue pages.
class _CompactHeader extends StatelessWidget {
  const _CompactHeader({
    required this.mediaItem,
    required this.metadata,
    required this.colorScheme,
    required this.onMinimize,
    required this.onTrackNavigation,
  });

  final MediaItem mediaItem;
  final PlayerMetadataController metadata;
  final ColorScheme colorScheme;
  final VoidCallback onMinimize;
  final Future<void> Function(BuildContext, MediaItem) onTrackNavigation;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(
      start: CodaTheme.pageInset + 48 + 12,
    ),
    child: Row(
      children: [
        Expanded(
          child: PlayerTrackSwipeTitles(
            current: mediaItem,
            builder: (item) => Builder(
              builder: (titleContext) => InkWell(
                onTap: _codaLeadsNowhere(item)
                    ? null
                    : () => onTrackNavigation(titleContext, item),
                child: _TitleLines(
                  item: item,
                  metadata: metadata,
                  colorScheme: colorScheme,
                  compact: true,
                ),
              ),
            ),
          ),
        ),
        _MinimizeButton(onPressed: onMinimize, overArtwork: false),
      ],
    ),
  );
}

/// The frosted sheet behind the controls: the cover's colors under white, or
/// under black in the dark. Paper mode leaves the plain page.
class CodaPlayerBackdrop extends ConsumerWidget {
  const CodaPlayerBackdrop({super.key, required this.artUri});

  final String? artUri;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final page = theme.scaffoldBackgroundColor;
    if (context.isPaper || artUri == null) return ColoredBox(color: page);
    // A slow phone has the one color the blur would come to.
    if (ref.watch(lowEndDeviceProvider)) {
      return ColoredBox(color: watchCodaWash(context, ref).fill);
    }
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: page),
          ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.compose(
                outer: const ColorFilter.matrix(CodaWash.vividMatrix),
                inner: ImageFilter.blur(
                  sigmaX: 46,
                  sigmaY: 46,
                  tileMode: TileMode.mirror,
                ),
              ),
              child: PlayerArtwork(
                artUri: artUri,
                colorScheme: theme.colorScheme,
                cacheWidth: 96,
              ),
            ),
          ),
          ColoredBox(color: CodaWash.veil(theme.brightness)),
        ],
      ),
    );
  }
}
