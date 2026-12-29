import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/library_tracks_folder_screen.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_refresh_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/cached_cover_image.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/service_library_settings.dart';

/// What a person keeps at a music service: its playlists, albums and
/// artists, each under its band.
class ServiceLibraryScreen extends ConsumerWidget {
  const ServiceLibraryScreen({super.key, required this.service});

  final LibraryService service;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(serviceLibraryProvider(service));
    final library = state.library;
    final problem = state.problem;
    final theme = Theme.of(context);
    return Scaffold(
      body: AppRefreshIndicator(
        onRefresh: ref.read(serviceLibraryProvider(service).notifier).sync,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            AppSliverHeader.page(title: service.label),
            AppRefreshIndicator.sliver(),
            if (problem != null || state.syncing || library.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      state.syncing
                          ? state.total == 0
                                ? l10n.serviceReading
                                : l10n.serviceReadingCount(
                                    state.done,
                                    state.total,
                                  )
                          : problem != null
                          ? serviceProblemText(l10n, service, problem)
                          : l10n.serviceLibraryEmpty,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            if (library.playlists.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: CodaSectionBand(title: l10n.searchPlaylists),
              ),
              SliverList.builder(
                itemCount: library.playlists.length,
                itemBuilder: (context, index) => _PlaylistRow(
                  service: service,
                  playlist: library.playlists[index],
                  last: index == library.playlists.length - 1,
                ),
              ),
            ],
            if (library.albums.isNotEmpty)
              SliverToBoxAdapter(
                child: ServiceAlbumShelf(
                  title: l10n.searchAlbums,
                  service: service,
                ),
              ),
            if (library.artists.isNotEmpty)
              SliverToBoxAdapter(
                child: ServiceArtistShelf(
                  title: l10n.searchArtists,
                  service: service,
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            const NavBarSliverSpacer(),
          ],
        ),
      ),
    );
  }
}

class _PlaylistRow extends ConsumerWidget {
  const _PlaylistRow({
    required this.service,
    required this.playlist,
    required this.last,
  });

  final LibraryService service;
  final ServicePlaylist playlist;
  final bool last;

  Future<void> _bringBack(BuildContext context, WidgetRef ref) async {
    final account = ref.read(serviceLibraryProvider(service).notifier);
    final yes = await showAppConfirmDialog(
      context,
      title: context.l10n.serviceBringBackTitle,
      message: playlist.name,
      confirmLabel: context.l10n.serviceBringBack,
    );
    if (yes) await account.bringBack(playlist.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final localId = service.localPlaylistId(playlist.id);
    // It may have been deleted since the last sync.
    final here = ref.watch(
      libraryCollectionsProvider.select(
        (library) => !library.isLoaded || library.playlistById(localId) != null,
      ),
    );
    final withheld = playlist.link == PlaylistLink.withheld;
    final row = CodaListRow(
      title: playlist.name,
      subtitle: withheld
          ? l10n.serviceWithheld(service.label)
          : !here
          ? l10n.serviceNotFollowed
          : [
              l10n.tracksCount(
                playlist.keys.isEmpty ? playlist.count : playlist.keys.length,
              ),
              if (playlist.owner.isNotEmpty) playlist.owner,
            ].join(' · '),
      cover: ServiceCover(url: playlist.cover, icon: Icons.queue_music),
      last: last,
      onTap: withheld
          ? null
          : !here
          ? () => unawaited(_bringBack(context, ref))
          : () => unawaited(
              pushPage<void>(
                context,
                (_) => LibraryTracksFolderScreen(
                  mode: LibraryTracksFolderMode.playlist,
                  playlistId: localId,
                ),
              ),
            ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
      child: row,
    );
  }
}

/// A picture as a service gave it, or [icon] on gray without one.
class ServiceCover extends StatelessWidget {
  const ServiceCover({
    super.key,
    required this.url,
    required this.icon,
    this.cacheWidth = 160,
  });

  final String? url;
  final IconData icon;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget blank(BuildContext _) => ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(child: Icon(icon, color: scheme.onSurfaceVariant)),
    );
    final url = this.url;
    return url == null
        ? blank(context)
        : LocalOrNetworkCoverImage(
            url: url,
            networkCacheWidth: cacheWidth,
            placeholder: blank,
          );
  }
}

typedef _Tile = Widget Function(BuildContext context, int index, double side);

int _pixels(BuildContext context, double side) =>
    (side * MediaQuery.devicePixelRatioOf(context)).ceil();

_Tile _albumTiles(List<ServiceAlbum> albums) => (context, index, side) {
  final album = albums[index];
  return CodaCoverTile(
    side: side,
    title: album.name,
    subtitle: album.artist,
    explicit: album.explicit,
    cover: ServiceCover(
      url: album.cover,
      icon: Icons.album,
      cacheWidth: _pixels(context, side),
    ),
    onTap: () => unawaited(
      pushPage<void>(
        context,
        (_) => AlbumScreen(
          albumId: album.id,
          albumName: album.name,
          coverUrl: album.cover,
          artistName: album.artist,
          tracks: album.tracks,
        ),
      ),
    ),
  );
};

_Tile _artistTiles(List<ServiceArtist> artists) => (context, index, side) {
  final artist = artists[index];
  return CodaCoverTile(
    side: side,
    round: true,
    title: artist.name,
    cover: ServiceCover(
      url: artist.picture,
      icon: Icons.person,
      cacheWidth: _pixels(context, side),
    ),
    onTap: () => unawaited(
      navigateToArtist(
        context,
        artistName: artist.name,
        coverUrl: artist.picture,
      ),
    ),
  );
};

/// The albums a person keeps at [service], in one line that opens them all.
class ServiceAlbumShelf extends ConsumerWidget {
  const ServiceAlbumShelf({super.key, required this.service, this.title});

  final LibraryService service;

  /// Null to name the service.
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(
      serviceLibraryProvider(service).select((s) => s.library.albums),
    );
    return _Shelf(
      title: title ?? context.l10n.serviceFrom(service.label),
      pageTitle: context.l10n.searchAlbums,
      count: albums.length,
      captionLines: 2,
      tile: _albumTiles(albums),
    );
  }
}

/// The artists a person follows at [service], in one line that opens them
/// all.
class ServiceArtistShelf extends ConsumerWidget {
  const ServiceArtistShelf({super.key, required this.service, this.title});

  final LibraryService service;
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artists = ref.watch(
      serviceLibraryProvider(service).select((s) => s.library.artists),
    );
    return _Shelf(
      title: title ?? context.l10n.serviceFrom(service.label),
      pageTitle: context.l10n.searchArtists,
      count: artists.length,
      captionLines: 1,
      tile: _artistTiles(artists),
    );
  }
}

class _Shelf extends StatelessWidget {
  const _Shelf({
    required this.title,
    required this.pageTitle,
    required this.count,
    required this.captionLines,
    required this.tile,
  });

  final String title;
  final String pageTitle;
  final int count;
  final int captionLines;
  final _Tile tile;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    return Column(
      children: [
        CodaSectionBand(
          title: title,
          onOpen: () => unawaited(
            pushPage<void>(
              context,
              (_) => _AllPage(
                title: pageTitle,
                count: count,
                captionLines: captionLines,
                tile: tile,
              ),
            ),
          ),
        ),
        CodaCoverShelf(
          itemCount: count,
          itemBuilder: tile,
          rows: 1,
          captionLines: captionLines,
        ),
      ],
    );
  }
}

/// Every cover of a shelf. There can be thousands, so it builds those in
/// view.
class _AllPage extends StatelessWidget {
  const _AllPage({
    required this.title,
    required this.count,
    required this.captionLines,
    required this.tile,
  });

  final String title;
  final int count;
  final int captionLines;
  final _Tile tile;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: CustomScrollView(
      slivers: [
        AppSliverHeader.page(title: title),
        SliverLayoutBuilder(
          builder: (context, constraints) {
            final measure = CodaCoverMeasure.of(constraints.crossAxisExtent);
            return SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: measure.columns,
                crossAxisSpacing: codaCoverGap,
                mainAxisExtent: CodaCoverMeasure.extent(
                  context,
                  measure.side,
                  lines: captionLines,
                ),
              ),
              itemCount: count,
              itemBuilder: (context, index) =>
                  tile(context, index, measure.side),
            );
          },
        ),
        const NavBarSliverSpacer(),
      ],
    ),
  );
}
