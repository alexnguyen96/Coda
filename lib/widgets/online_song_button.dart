import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/catalog_playback.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/download_item.dart' show DownloadStatus;
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/motion/glyph_swap.dart';
import 'package:mornye/widgets/track_card.dart' show songRowButton;
import 'package:mornye/widgets/track_detail_actions.dart';

/// The button of a song found online, for what a tap on the song does not
/// do ([songTapStreamsProvider]): it plays all of the song over the internet
/// and goes on with the list, or downloads it and shows how that goes. The
/// download is offered for songs the Library keeps ([saved]); a song from
/// elsewhere has it in its menu. Nothing shows where songs cannot stream.
class OnlineSongButton extends ConsumerWidget {
  const OnlineSongButton({
    super.key,
    required this.track,
    this.inLibrary = false,
    this.saved = false,
    this.queue,
    this.queueIndex = 0,
    this.onDownload,
    this.onPlay,
    this.size = 24,
    this.overArtwork = false,
  });

  final Track track;

  /// Whether the song has a file here, so there is nothing to download.
  final bool inLibrary;

  /// Whether its album or playlist was added to the Library.
  final bool saved;

  /// The list holding [track] at [queueIndex], which plays on after it.
  final List<Track>? queue;
  final int queueIndex;

  /// Downloads or plays the song in the caller's way; else
  /// [downloadSingleTrack] and [playCatalogSong].
  final VoidCallback? onDownload;
  final VoidCallback? onPlay;
  final double size;

  /// On a cover, where a bare outline gets lost in the artwork: Material
  /// shows its filled icon button.
  final bool overArtwork;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(songTapStreamsProvider)
      ? _download(context, ref)
      : ref.watch(songsStreamProvider)
      ? _play(context, ref)
      : const SizedBox.shrink();

  Widget _button(
    BuildContext context, {
    required String tooltip,
    required Widget icon,
    required VoidCallback onPressed,
  }) => overArtwork && !context.isMornye
      ? AppIconButton.filled(tooltip: tooltip, icon: icon, onPressed: onPressed)
      : AppIconButton(
          tooltip: tooltip,
          iconSize: size,
          padding: EdgeInsets.zero,
          constraints: songRowButton(context),
          icon: icon,
          onPressed: onPressed,
        );

  Color _ink(BuildContext context, {bool strong = false}) {
    final colors = Theme.of(context).colorScheme;
    return overArtwork && !context.isMornye
        ? colors.onPrimary
        : strong || context.isMornye
        ? colors.primary
        : colors.onSurfaceVariant;
  }

  Widget _play(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(
      currentMediaItemProvider.select((item) => playerIsOn(item.value, track)),
    );
    final playing = current && ref.watch(playbackPlayingProvider);
    final loading = playing && ref.watch(playbackLoadingProvider);
    final bare = overArtwork && !context.isMornye;
    return _button(
      context,
      tooltip: playing ? l10n.actionPause : l10n.tooltipPlay,
      // Play, the spinner and pause trade places on a spring.
      icon: GlyphSwap(
        value: (current, playing, loading),
        child: loading
            ? AppLoadingIndicator(
                size: size * 0.7,
                strokeWidth: 2,
                color: _ink(context, strong: true),
              )
            : Icon(
                playing
                    ? (bare ? Icons.pause : Icons.pause_circle_filled_rounded)
                    : bare
                    ? Icons.play_arrow
                    : current
                    ? Icons.play_circle_fill_rounded
                    : Icons.play_circle_outline_rounded,
                color: _ink(context, strong: current),
              ),
      ),
      onPressed: current
          ? () =>
                ref.read(musicPlayerControllerProvider).togglePlayPause(playing)
          : onPlay ??
                () => unawaited(
                  playCatalogSong(
                    context,
                    ref,
                    track,
                    queue: queue,
                    queueIndex: queueIndex,
                  ),
                ),
    );
  }

  Widget _download(BuildContext context, WidgetRef ref) {
    final download = ref.watch(
      downloadQueueLookupProvider.select((lookup) {
        final item = lookup.byTrackId[track.id];
        return item == null
            ? null
            : (
                id: item.id,
                status: item.status,
                progress: (item.progress * 50).round() / 50,
              );
      }),
    );
    final status = download?.status;
    final underWay = switch (status) {
      DownloadStatus.queued ||
      DownloadStatus.downloading ||
      DownloadStatus.finalizing => true,
      _ => false,
    };
    final retry =
        status == DownloadStatus.failed || status == DownloadStatus.skipped;
    if (!underWay &&
        (inLibrary ||
            status == DownloadStatus.completed ||
            (!saved && !retry))) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final queue = ref.read(downloadQueueProvider.notifier);
    return _button(
      context,
      tooltip: underWay
          ? l10n.desktopDownloadsCancel
          : retry
          ? l10n.dialogRetry
          : l10n.dialogDownload,
      icon: GlyphSwap(
        value: (underWay, retry),
        child: underWay
            ? _Progress(
                value: download!.progress,
                size: size,
                color: _ink(context, strong: true),
              )
            : AppIcon.adaptive(
                retry ? Icons.refresh : Icons.download_outlined,
                size: overArtwork ? null : size,
                color: _ink(context),
              ),
      ),
      onPressed: underWay
          ? () => queue.dismissItem(download!.id)
          : retry
          ? () => queue.retryItem(download!.id)
          : onDownload ??
                // The button itself shows the download.
                () => downloadSingleTrack(context, ref, track, announce: false),
    );
  }
}

/// How far a download is, around the sign that calls it off.
class _Progress extends StatelessWidget {
  const _Progress({
    required this.value,
    required this.size,
    required this.color,
  });

  final double value;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: CircularProgressIndicator(
            value: value <= 0 ? null : value.clamp(0.0, 1.0),
            strokeWidth: 2,
            color: color,
            backgroundColor: color.withValues(alpha: 0.2),
          ),
        ),
        Icon(Icons.stop_rounded, size: size * 0.5, color: color),
      ],
    ),
  );
}
