import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/library_tracks_folder_screen.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/cached_cover_image.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

/// One thing kept at a service: a line of a list, or a cover of [side].
class _Entry extends StatelessWidget {
  const _Entry({
    required this.title,
    this.subtitle = '',
    this.lineSubtitle,
    required this.cover,
    required this.icon,
    this.explicit = false,
    this.round = false,
    required this.side,
    required this.last,
    required this.onTap,
  });

  final String title;
  final String subtitle;

  /// What a line has the room to say instead of [subtitle].
  final String? lineSubtitle;
  final String? cover;
  final IconData icon;
  final bool explicit;
  final bool round;
  final double? side;
  final bool last;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final side = this.side;
    final picture = _ServiceCover(url: cover, icon: icon, side: side ?? 44);
    if (side != null) {
      return CodaCoverTile(
        side: side,
        round: round,
        title: title,
        subtitle: subtitle,
        explicit: explicit,
        cover: picture,
        onTap: onTap,
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
      child: CodaListRow(
        title: title,
        subtitle: lineSubtitle ?? subtitle,
        explicit: explicit,
        round: round,
        cover: picture,
        last: last,
        onTap: onTap,
      ),
    );
  }
}

/// A picture as a service gave it, or [icon] on gray without one.
class _ServiceCover extends StatelessWidget {
  const _ServiceCover({
    required this.url,
    required this.icon,
    required this.side,
  });

  final String? url;
  final IconData icon;
  final double side;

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
            networkCacheWidth: (side * MediaQuery.devicePixelRatioOf(context))
                .ceil(),
            placeholder: blank,
          );
  }
}

class ServicePlaylistEntry extends ConsumerWidget {
  const ServicePlaylistEntry({
    super.key,
    required this.service,
    required this.playlist,
    this.side,
    this.last = false,
  });

  final LibraryService service;
  final ServicePlaylist playlist;
  final double? side;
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
    // It may have been deleted since the last sync, and has a cover of ours
    // where the service has none.
    final (here, ownCover) = ref.watch(
      libraryCollectionsProvider.select((library) {
        final local = library.playlistById(localId);
        return (!library.isLoaded || local != null, local?.coverImagePath);
      }),
    );
    final withheld = playlist.link == PlaylistLink.withheld;
    final unread = playlist.link == PlaylistLink.unread;
    final standing = withheld
        ? l10n.serviceWithheld(service.label)
        : unread
        ? l10n.serviceUnreadPlaylist
        : !here
        ? l10n.serviceNotFollowed
        : null;
    final songs = l10n.tracksCount(playlist.songs);
    return _Entry(
      title: playlist.name,
      subtitle: standing ?? songs,
      lineSubtitle:
          standing ??
          [songs, if (playlist.owner.isNotEmpty) playlist.owner].join(' · '),
      cover: playlist.cover ?? ownCover,
      icon: Icons.queue_music,
      side: side,
      last: last,
      onTap: withheld
          ? null
          : unread
          ? () => unawaited(
              ref.read(serviceLibraryProvider(service).notifier).retry(),
            )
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
  }
}

class ServiceAlbumEntry extends StatelessWidget {
  const ServiceAlbumEntry({
    super.key,
    required this.album,
    this.side,
    this.last = false,
  });

  final ServiceAlbum album;
  final double? side;
  final bool last;

  @override
  Widget build(BuildContext context) => _Entry(
    title: album.name,
    subtitle: album.artist,
    lineSubtitle: [
      if (album.artist.isNotEmpty) album.artist,
      if (album.year.isNotEmpty) album.year,
    ].join(' · '),
    cover: album.cover,
    icon: Icons.album,
    explicit: album.explicit,
    side: side,
    last: last,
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
}

class ServiceArtistEntry extends StatelessWidget {
  const ServiceArtistEntry({
    super.key,
    required this.artist,
    this.side,
    this.last = false,
  });

  final ServiceArtist artist;
  final double? side;
  final bool last;

  @override
  Widget build(BuildContext context) => _Entry(
    title: artist.name,
    cover: artist.picture,
    icon: Icons.person,
    round: true,
    side: side,
    last: last,
    onTap: () => unawaited(
      navigateToArtist(
        context,
        artistName: artist.name,
        coverUrl: artist.picture,
      ),
    ),
  );
}

/// An online album the person added to the Library. It opens with the songs
/// it was added with.
class SavedAlbumEntry extends ConsumerWidget {
  const SavedAlbumEntry({super.key, required this.album, required this.side});

  final SavedAlbum album;
  final double side;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final tracks = await ref
        .read(savedAlbumsProvider.notifier)
        .tracks(album.key)
        .catchError((Object _) => <Track>[]);
    if (!context.mounted) return;
    await pushPage<void>(
      context,
      (_) => AlbumScreen(
        albumId: album.id,
        albumName: album.name,
        coverUrl: album.cover,
        artistName: album.artist.isEmpty ? null : album.artist,
        extensionId: album.source,
        tracks: tracks,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Entry(
    title: album.name,
    subtitle: album.artist,
    cover: album.cover,
    icon: Icons.album,
    explicit: album.explicit,
    side: side,
    last: false,
    onTap: () => unawaited(_open(context, ref)),
  );
}
