import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/catalog_playback.dart';
import 'package:mornye/controllers/library_save.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/collection_playback_provider.dart';
import 'package:mornye/providers/collection_track_files_provider.dart';
import 'package:mornye/providers/hidden_songs_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/love_controls.dart';
import 'package:mornye/widgets/album_detail_header.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/collection_hero/hero_buttons.dart';
import 'package:mornye/widgets/collection_hero/hero_scope.dart';
import 'package:mornye/widgets/collection_queue_actions.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/expressive_button_group.dart';
import 'package:mornye/widgets/header_toolbar_actions.dart';

/// A selection, a scroll or the More menu can rebuild the same header.
/// Recheck its immutable track list only when the loved songs change.
final _allLoved = Provider.autoDispose.family<bool, List<Track>>((ref, tracks) {
  if (tracks.isEmpty) return false;
  ref.watch(libraryCollectionsProvider.select((state) => state.loved));
  return tracks.every(ref.read(libraryCollectionsProvider).isLoved);
});

/// Love all, download all and add to playlist buttons of a track collection
/// header, laid out for desktop, Mornye or Material. All three are disabled
/// while [tracks] is empty.
///
/// While songs stream as they are tapped ([songTapStreamsProvider]) the page
/// plays as a whole too, and is added to the Library first: only then does
/// its download button come, in the place of the one that added it.
class CollectionHeaderActions extends StatelessWidget {
  const CollectionHeaderActions({
    super.key,
    required this.tracks,
    required this.onLoveAll,
    required this.downloadIcon,
    required this.onDownloadAll,
    required this.addToPlaylistIcon,
    required this.onAddToPlaylist,
    this.collection,
    this.tonalDownload = false,
  });

  final List<Track> tracks;

  /// What is added to the Library; null for a list that cannot be.
  final OnlineCollection? collection;
  final VoidCallback onLoveAll;

  /// The Material download glyph; Mornye uses its filled arrow.
  final IconData downloadIcon;

  /// Hands back the future of its question or picker, which the menu holds.
  final Future<void> Function() onDownloadAll;
  final bool tonalDownload;
  final IconData addToPlaylistIcon;
  final VoidCallback onAddToPlaylist;

  /// The phone menu uses the header's actions, including confirmation and
  /// playlist-specific options. Queue actions require a playable file. With
  /// [shareAsks] the ways to share are the menu's next page.
  Future<void> showMore(
    BuildContext button,
    WidgetRef ref, {
    required VoidCallback? onShare,
    bool shareAsks = false,
    required List<ContextMenuAction> Function() otherActions,
    ContextMenuAction? find,
    MenuSubject? subject,
  }) async {
    final page = ref.context;
    final enabled = tracks.isNotEmpty;
    final media = enabled && ref.read(playerUiEnabledProvider)
        ? await catalogQueueMedia(
            ref,
            tracks,
          ).catchError((Object _) => <PlayableMedia>[])
        : const <PlayableMedia>[];
    if (!page.mounted || !button.mounted) return;
    final l10n = page.l10n;
    final allLoved = ref.read(_allLoved(tracks));
    final collection = isDesktopPlatform ? null : this.collection;
    final saved =
        collection != null &&
        ref.read(onlineCollectionSavedProvider(collection.ref));
    await showHeaderMenu(
      button,
      subject: subject,
      quickActions: [
        ContextMenuAction(
          icon: downloadIcon,
          label: l10n.dialogDownload,
          kind: MenuKind.download,
          hosted: true,
          onSelected: enabled ? onDownloadAll : null,
        ),
        if (LoveControls.shown)
          ContextMenuAction(
            icon: allLoved ? Icons.favorite : Icons.favorite_border,
            label: allLoved ? l10n.mornyeFavorited : l10n.mornyeFavorite,
            kind: MenuKind.love,
            checked: allLoved,
            onSelected: enabled ? onLoveAll : null,
          ),
        ContextMenuAction(
          icon: Icons.ios_share,
          label: l10n.trackMetadataShare,
          kind: MenuKind.share,
          hosted: shareAsks,
          onSelected: onShare,
        ),
      ],
      groups: [
        [
          ?find,
          ContextMenuAction(
            icon: Icons.playlist_add,
            label: l10n.collectionAddToPlaylist,
            kind: MenuKind.addToPlaylist,
            onSelected: enabled ? onAddToPlaylist : null,
          ),
          if (collection != null && !saved)
            ContextMenuAction(
              icon: Icons.library_add_outlined,
              label: l10n.libraryAddCollection,
              onSelected: enabled
                  ? () => addToLibrary(page, ref, collection)
                  : null,
            )
          else if (collection != null && removable(ref, collection))
            ContextMenuAction(
              icon: Icons.remove_circle_outline,
              label: l10n.libraryRemoveCollection,
              kind: MenuKind.asks,
              onSelected: () => removeFromLibrary(page, ref, collection),
            ),
        ],
        if (media.isNotEmpty)
          queuePlacementActions(l10n, ({required playNext}) async {
            if (page.mounted) {
              await ref
                  .read(musicPlayerControllerProvider)
                  .enqueueMedia(media, playNext: playNext);
            }
          }),
        otherActions(),
      ],
    );
  }

  /// An album kept at a service is taken out there.
  static bool removable(WidgetRef ref, OnlineCollection collection) {
    if (!collection.isAlbum) return true;
    final key = onlineCollectionKey(collection.id, collection.source);
    return ref.read(savedAlbumsProvider).any((album) => album.key == key);
  }

  @override
  Widget build(BuildContext context) => Consumer(
    builder: (context, ref, _) {
      final streams = ref.watch(songTapStreamsProvider);
      final collection = this.collection;
      return _build(
        context,
        ref,
        streams: streams,
        adds:
            streams &&
                collection != null &&
                !ref.watch(onlineCollectionSavedProvider(collection.ref))
            ? collection
            : null,
      );
    },
  );

  /// With [streams] the main button plays; [adds] is what the button beside
  /// it adds to the Library, instead of downloading it.
  Widget _build(
    BuildContext context,
    WidgetRef ref, {
    required bool streams,
    required OnlineCollection? adds,
  }) {
    final enabled = tracks.isNotEmpty;
    final mornye = context.isMornye;
    final place = HeroScope.placeOf(context);
    final page = ref.context;
    final take = (
      icon: adds == null ? downloadIcon : Icons.library_add_outlined,
      label: adds == null
          ? context.l10n.dialogDownload
          : context.l10n.libraryAddCollection,
      onPressed: !enabled
          ? null
          : adds == null
          ? () => unawaited(onDownloadAll())
          : () => unawaited(addToLibrary(page, ref, adds)),
    );
    if (place == HeroPlace.corner) {
      if (streams) {
        return CatalogPlayButton(
          tracks: tracks,
          builder: (icon, label, playing, onPressed) => HeroMainButton(
            icon: icon,
            label: label,
            playing: playing,
            onPressed: onPressed,
          ),
        );
      }
      return HeroMainButton(
        icon: downloadIcon,
        label: context.l10n.downloadAllCount(tracks.length),
        onPressed: enabled ? onDownloadAll : null,
      );
    }
    final love = Consumer(
      builder: (context, ref, _) {
        final allLoved = ref.watch(_allLoved(tracks));
        if (place == HeroPlace.row) {
          return HeroRowButton(
            icon: allLoved ? Icons.favorite : Icons.favorite_border,
            selected: allLoved,
            iconColor: allLoved ? Theme.of(context).colorScheme.error : null,
            label: allLoved
                ? context.l10n.trackOptionRemoveFromLoved
                : context.l10n.tooltipLoveAll,
            onPressed: enabled ? onLoveAll : null,
          );
        }
        return HeaderCircleButton(
          icon: allLoved ? Icons.favorite : Icons.favorite_border,
          selected: allLoved,
          tonal: true,
          iconColor: allLoved ? Theme.of(context).colorScheme.error : null,
          tooltip: allLoved
              ? context.l10n.trackOptionRemoveFromLoved
              : context.l10n.tooltipLoveAll,
          onPressed: enabled ? onLoveAll : null,
        );
      },
    );
    if (place == HeroPlace.row) {
      return HeroActionRow(
        children: [
          HeroRowButton(
            icon: addToPlaylistIcon,
            label: context.l10n.tooltipAddToPlaylist,
            onPressed: enabled ? onAddToPlaylist : null,
          ),
          if (streams)
            HeroRowButton(
              icon: take.icon,
              label: take.label,
              onPressed: take.onPressed,
            ),
          love,
        ],
      );
    }
    final download = HeaderFilledButton(
      icon: mornye ? CupertinoIcons.arrow_down_circle_fill : downloadIcon,
      tonal: tonalDownload,
      label: mornye
          ? context.l10n.dialogDownload
          : context.l10n.downloadAllCount(tracks.length),
      onPressed: enabled ? onDownloadAll : null,
    );
    final takeCircle = HeaderCircleButton(
      icon: adds == null && mornye ? CupertinoIcons.arrow_down : take.icon,
      tonal: true,
      tooltip: take.label,
      onPressed: take.onPressed,
    );
    final addToPlaylist = HeaderCircleButton(
      // A plus would look like the button that adds to the Library.
      icon: streams ? Icons.playlist_add : addToPlaylistIcon,
      tonal: true,
      tooltip: context.l10n.tooltipAddToPlaylist,
      onPressed: enabled ? onAddToPlaylist : null,
    );
    if (isDesktopPlatform) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: mornye ? 12 : 10,
        // A narrow Material header shortens the download label rather than
        // pushing the last button out.
        children: [
          if (LoveControls.shown) love,
          mornye ? download : Flexible(child: download),
          addToPlaylist,
        ],
      );
    }
    if (CodaBareControls.of(context)) {
      return _CodaCatalogActions(
        tracks: tracks,
        icons: [
          addToPlaylist,
          HeaderCircleButton(
            icon: adds == null ? CupertinoIcons.arrow_down : CupertinoIcons.add,
            tooltip: take.label,
            onPressed: take.onPressed,
          ),
          if (LoveControls.shown) love,
        ],
      );
    }
    final main = streams
        ? CatalogPlayButton(
            tracks: tracks,
            builder: (icon, label, _, onPressed) => HeaderFilledButton(
              icon: icon,
              label: label,
              onPressed: onPressed,
            ),
          )
        : download;
    if (mornye) {
      final gap = SizedBox(width: streams ? 10 : 16);
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (LoveControls.shown) ...[love, gap],
          Flexible(child: SizedBox(width: 172, child: main)),
          if (streams) ...[gap, takeCircle],
          gap,
          addToPlaylist,
        ],
      );
    }
    return ExpressiveButtonGroup(
      flexible: const {1},
      children: [love, main, if (streams) takeCircle, addToPlaylist],
    );
  }
}

/// The button that plays all of [tracks] over the internet, or pauses it.
class CatalogPlayButton extends ConsumerWidget {
  const CatalogPlayButton({
    super.key,
    required this.tracks,
    required this.builder,
  });

  final List<Track> tracks;
  final Widget Function(
    IconData icon,
    String label,
    bool playing,
    VoidCallback? onPressed,
  )
  builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(currentTrackIndexProvider(tracks)) >= 0;
    final playing = current && ref.watch(playbackPlayingProvider);
    return builder(
      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      playing ? l10n.actionPause : l10n.tooltipPlay,
      playing,
      tracks.isEmpty
          ? null
          : current
          ? () =>
                ref.read(musicPlayerControllerProvider).togglePlayPause(playing)
          : () => unawaited(playCatalogList(context, ref, tracks)),
    );
  }
}

/// Play and Shuffle join the page's [icons] where its songs stream, or once
/// some of them are on this device, and play those.
class _CodaCatalogActions extends ConsumerWidget {
  const _CodaCatalogActions({required this.tracks, required this.icons});

  final List<Track> tracks;
  final List<Widget> icons;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final streams = tracks.isNotEmpty && ref.watch(songsStreamProvider);
    final media =
        streams || tracks.isEmpty || !ref.watch(playerUiEnabledProvider)
        ? const <PlayableMedia>[]
        : ref
                  .watch(
                    collectionOwnedMediaProvider(
                      CollectionTrackFilesRequest(tracks),
                    ),
                  )
                  .value ??
              const <PlayableMedia>[];
    if (media.isEmpty && !streams) return CodaActions(icons: icons);
    final l10n = context.l10n;
    final current = ref.watch(currentTrackIndexProvider(tracks)) >= 0;
    final playing = current && ref.watch(playbackPlayingProvider);
    Future<void> play({required bool shuffle}) async {
      if (streams) {
        return playCatalogList(context, ref, tracks, shuffle: shuffle);
      }
      final player = ref.read(musicPlayerControllerProvider);
      await player.setShuffle(shuffle);
      await player.playAll(
        media,
        initialIndex: shuffle
            ? shuffleStartOf(ref, media, (song) => (song.title, song.artist))
            : 0,
      );
    }

    return CodaActions(
      play: (
        icon: playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
        label: playing ? l10n.actionPause : l10n.tooltipPlay,
        onPressed: current
            ? () => ref
                  .read(musicPlayerControllerProvider)
                  .togglePlayPause(playing)
            : () => play(shuffle: false),
      ),
      shuffle: (
        icon: CupertinoIcons.shuffle,
        label: l10n.actionShuffle,
        onPressed: () => play(shuffle: true),
      ),
      icons: icons,
    );
  }
}
