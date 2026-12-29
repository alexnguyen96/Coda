import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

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
import 'package:mornye/widgets/coda/coda_lyric_flight.dart';
import 'package:mornye/widgets/coda/coda_scrubber.dart';
import 'package:mornye/widgets/coda/coda_status_strip.dart';
import 'package:mornye/widgets/lyric_mark.dart';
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
import 'package:mornye/widgets/player_volume_control.dart';
import 'package:mornye/widgets/scroll_edge_fade.dart';
import 'package:mornye/widgets/tap_place_text.dart';

part 'coda_player_stage.dart';

/// The iOS 9 player: the artwork from side to side at the top, the scrubber
/// on its lower edge, the names under it, the transport between shuffle and
/// repeat, the volume, and a row of four buttons.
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
    this.coverLyrics,
    this.coverLyricsGround,
    this.coverLyricsOpen = false,
    required this.footer,
    required this.coverTapLabel,
    required this.onCoverTap,
    required this.onPageChanged,
    required this.onMinimize,
    required this.onOpenDetails,
    required this.onOpenAlbum,
    required this.onOpenArtist,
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

  /// The button with what can be done with the lyrics or the transcript. It
  /// stands in the bar over them, or on them where there is no bar.
  final Widget? lyricsOptions;

  /// The lyrics page put its controls away while nothing touches it.
  final bool controlsHidden;

  /// An animated cover fills the player and [coverBar] stands in for the
  /// controls.
  final bool coverFills;
  final Widget coverBar;

  /// The small lyrics for the cover's own place, and what they stand on there.
  /// Null for anything but a song.
  final Widget? coverLyrics;
  final Widget? coverLyricsGround;

  /// Whether they stand over the cover, or did when the large ones opened.
  final bool coverLyricsOpen;

  /// The row with the output, the lyrics, the queue and the menu.
  final Widget footer;

  /// What a tap on the large cover does while nothing stands beside it.
  final String? coverTapLabel;
  final VoidCallback? onCoverTap;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onMinimize;

  /// Opens what is known of the song.
  final ValueChanged<MediaItem> onOpenDetails;

  /// Opens the song's album, an episode's show or a file's book.
  final ValueChanged<MediaItem> onOpenAlbum;

  /// Opens the artist named at a place in the item's artist line.
  final void Function(MediaItem item, int place) onOpenArtist;

  /// The volume's row. Nothing in this player hides it, so a choice made in
  /// another style does not either.
  static const _volume = 40.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:coverSize, :snippet) = ref.watch(
      settingsProvider.select(
        (s) =>
            (coverSize: s.playerCoverSize, snippet: s.playerShowLyricSnippet),
      ),
    );
    final kind = mediaKindOf(mediaItem);
    // No swipe changes the song here, only the buttons do.
    return LayoutBuilder(
      builder: (context, box) {
        final scale = (MediaQuery.textScalerOf(context).scale(17) / 17).clamp(
          1.0,
          3.0,
        );
        // What the names and controls need under the artwork.
        final names =
            50.0 * scale + (snippet || kind.isSpoken ? 26 * scale : 0);
        final needed =
            30 * scale + names + CodaPlayerTransport.height + _volume + 16;
        return landscape
            ? _landscape(context, box, coverSize: coverSize)
            : _portrait(context, box, needed: needed, coverSize: coverSize);
      },
    );
  }

  Widget _portrait(
    BuildContext context,
    BoxConstraints box, {
    required double needed,
    required double coverSize,
  }) => Column(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, constraints) => _CodaStage(
            player: this,
            room: constraints.biggest,
            needed: needed,
            coverSize: coverSize,
          ),
        ),
      ),
      PlayerLyricsControlsCollapse(
        hidden: (page == 1 && controlsHidden) || coverFills,
        child: footer,
      ),
    ],
  );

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

  /// The small cover over the lyrics or the queue leads back to the player.
  Widget _compactArtwork(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.nowPlayingTabPlayer,
    child: GestureDetector(
      key: const ValueKey('coda-player-small-artwork'),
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
              cacheWidth: PlayerArtwork.transitionCacheWidth(context),
            ),
          ),
        ),
      ),
    ),
  );

  /// The large cover gives way to the lyrics, and closes a panel that stands
  /// beside it.
  Widget _expandedArtwork(BuildContext context) {
    final open = page != 0;
    final tap = open ? () => onPageChanged(0) : onCoverTap;
    final covered = coverLyricsOpen && !open;
    return ExcludeSemantics(
      excluding: covered,
      child: PlayerArtworkDragRegion(
        child: Semantics(
          button: tap != null,
          label: open ? context.l10n.nowPlayingTabPlayer : coverTapLabel,
          child: GestureDetector(
            key: const ValueKey('coda-player-artwork'),
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: PlayerTransitionArtwork(
              artworkKey: expandedArtworkKey,
              // A moving cover rests under the lyrics.
              child: TickerMode(
                enabled: !covered,
                child: SizedBox.expand(child: ClipRect(child: artwork)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// How the small lyrics come over the cover and leave it.
  static Duration _coverLyricsFade(BuildContext context) =>
      Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 280);

  /// The large cover with the small lyrics over it, beside the controls.
  Widget _artworkBeside(BuildContext context) {
    final words = coverLyricsOpen && page == 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        _expandedArtwork(context),
        IgnorePointer(
          ignoring: !words,
          child: AnimatedSwitcher(
            duration: _coverLyricsFade(context),
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, ?current]),
            child: words
                ? ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [?coverLyricsGround, ?coverLyrics],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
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
  Widget _controls(BuildContext context) => LayoutBuilder(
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
                  player: this,
                  grow: math
                      .min(box.maxWidth / 320, box.maxHeight / 200)
                      .clamp(1.0, 1.25),
                ),
              ),
              _transport(),
              PlayerVolumeControl(foreground: colorScheme.onSurface),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _panelContent(BuildContext context, {Widget? options}) => page == 2
      ? Padding(
          key: const ValueKey('coda-queue'),
          padding: const EdgeInsets.only(top: 12),
          // Its last row fades out over the seek line, as the lyrics do.
          child: ScrollEdgeFade(
            fadeContent: true,
            size: 32,
            child: MornyePlayerQueue(
              colorScheme: colorScheme,
              foreground: colorScheme.onSurface,
            ),
          ),
        )
      : Stack(
          key: const ValueKey('coda-lyrics'),
          fit: StackFit.expand,
          children: [
            ClipRect(child: lyrics),
            if (options != null)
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
                  child: _artworkBeside(context),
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
                              Expanded(child: _controls(context)),
                            ],
                          );
                          final needed =
                              28.0 +
                              26 +
                              CodaPlayerTransport.height +
                              _volume +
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
                    : _FadeIn(
                        key: const ValueKey('panel'),
                        child: _panelContent(context, options: lyricsOptions),
                      ),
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

/// Fades in once, where it takes the place of something else.
class _FadeIn extends StatelessWidget {
  const _FadeIn({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = PlayerLyricsControlsVisibility.motion(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motion.duration,
      curve: motion.curve,
      builder: (context, shown, child) =>
          Opacity(opacity: shown.clamp(0, 1), child: child),
      child: child,
    );
  }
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
  const _Names({required this.player, required this.grow});

  final CodaPlayerLayout player;

  /// How much larger than on iOS 9's 320 points the type is.
  final double grow;

  @override
  Widget build(BuildContext context) {
    final kind = mediaKindOf(player.mediaItem);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _TitleLines(item: player.mediaItem, player: player, grow: grow),
        if (kind.isSong)
          PlayerLyricPreview(
            metadata: player.metadata,
            seekPreview: player.seekPreview,
            colorScheme: player.colorScheme,
            onTap: () => player.onPageChanged(1),
          )
        else
          PlayerSpokenDetails(
            kind: kind,
            color: player.colorScheme.onSurfaceVariant,
          ),
      ],
    );
  }
}

/// The name of what plays and who it is by. A song's name opens its details,
/// the album's name the album and an artist's name that artist. The name of
/// an episode or a book opens the show or the book.
class _TitleLines extends ConsumerWidget {
  const _TitleLines({
    required this.item,
    required this.player,
    this.grow = 1,
    this.compact = false,
  });

  final MediaItem item;
  final CodaPlayerLayout player;
  final double grow;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playbackPlayingProvider);
    final colorScheme = player.colorScheme;
    final text = Theme.of(context).textTheme;
    final kind = mediaKindOf(item);
    final album = (item.album ?? '').trim();
    final artist = playerSubtitle(context, ref, item);
    final named = artist.trim().isNotEmpty;
    final second = [
      artist,
      if (!compact && kind.isSong) album,
    ].where((part) => part.trim().isNotEmpty).join(' \u2013 ');
    // A station's second line is what is on air, with nowhere to go.
    final toAlbum = kind.isLive || (album.isEmpty && (kind.isSong || !named))
        ? null
        : () => player.onOpenAlbum(item);
    final onName = kind.isSong ? () => player.onOpenDetails(item) : toAlbum;
    final ValueChanged<int>? toPlace = kind.isSong && named
        ? (place) => place > artist.length
              ? toAlbum?.call()
              : player.onOpenArtist(item, place)
        : toAlbum == null
        ? null
        : (_) => toAlbum();
    // Room for a finger over and under the two lines.
    final scaler = MediaQuery.textScalerOf(context);
    final edge = compact
        ? ((_StageLayout.header -
                      scaler.scale(16) * 1.25 -
                      scaler.scale(13) * 1.3) /
                  2)
              .clamp(0.0, 8.0)
        : 6.0;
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
          Semantics(
            button: onName != null,
            onTapHint: kind.isSong ? context.l10n.nowPlayingDetails : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onName,
              child: Padding(
                padding: EdgeInsets.only(top: edge),
                child: PlayerMetadataTitle(
                  mediaItem: item,
                  metadata: player.metadata,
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
            ),
          ),
        ),
        line(
          (item.id, second),
          TapPlaceText(
            second,
            onTap: toPlace,
            padding: EdgeInsets.only(bottom: edge),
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

/// The names beside the small cover of the lyrics and queue pages, and the
/// lyrics' options or the arrow that closes the player.
class _CompactHeader extends StatelessWidget {
  const _CompactHeader({required this.player, required this.lyrics});

  final CodaPlayerLayout player;

  /// Whether it is over the lyrics.
  final bool lyrics;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    // The bar is as high as the cover; two lines fit it up to here.
    maxScaleFactor: 1.6,
    child: Padding(
      padding: const EdgeInsetsDirectional.only(
        start: CodaTheme.pageInset + 48 + 12,
      ),
      child: Row(
        children: [
          Expanded(
            child: _TitleLines(
              item: player.mediaItem,
              player: player,
              compact: true,
            ),
          ),
          if (lyrics && player.lyricsOptions != null)
            player.lyricsOptions!
          else
            _MinimizeButton(onPressed: player.onMinimize, overArtwork: false),
        ],
      ),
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
