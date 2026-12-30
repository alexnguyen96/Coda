import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/services/cover_cache_manager.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_snack_bar.dart';

final _log = AppLogger('LibrarySave');

/// An album or playlist found online, as the Library takes it.
@immutable
class OnlineCollection {
  const OnlineCollection.album({
    required this.id,
    required this.source,
    required this.name,
    required this.artist,
    required this.cover,
    required this.tracks,
  }) : isAlbum = true;

  const OnlineCollection.playlist({
    required this.id,
    required this.source,
    required this.name,
    required this.cover,
    required this.tracks,
  }) : isAlbum = false,
       artist = '';

  final bool isAlbum;
  final String id;

  /// The extension it comes from.
  final String? source;
  final String name;
  final String artist;
  final String? cover;
  final List<Track> tracks;

  OnlineCollectionRef get ref => (album: isAlbum, id: id, source: source);
}

/// What tells an [OnlineCollection] from another.
typedef OnlineCollectionRef = ({bool album, String id, String? source});

/// The id of the Library's own playlist made from an online one. Always the
/// same one, so it is never added twice.
String savedPlaylistId(String id, String? source) {
  final sum = sha1.convert(utf8.encode(onlineCollectionKey(id, source)));
  return 'pl_online_${'$sum'.substring(0, 20)}';
}

/// Whether an online album or playlist is in the Library.
final onlineCollectionSavedProvider = Provider.autoDispose
    .family<bool, OnlineCollectionRef>(
      (ref, at) => at.album
          ? ref.watch(albumSavedProvider((id: at.id, source: at.source)))
          : ref.watch(
              libraryCollectionsProvider.select(
                (library) =>
                    library.playlistById(savedPlaylistId(at.id, at.source)) !=
                    null,
              ),
            ),
    );

/// Adds [collection] to the Library: an album among the albums, a playlist as
/// one of the person's own, which they can change from then on.
Future<void> addToLibrary(
  BuildContext context,
  WidgetRef ref,
  OnlineCollection collection,
) async {
  final (:tracks, :name, :source, :id) = (
    tracks: collection.tracks,
    name: collection.name,
    source: collection.source,
    id: collection.id,
  );
  if (tracks.isEmpty) return;
  final l10n = context.l10n;
  try {
    if (collection.isAlbum) {
      await ref
          .read(savedAlbumsProvider.notifier)
          .save(
            SavedAlbum.of(
              id: id,
              source: source,
              name: name,
              artist: collection.artist,
              cover: collection.cover,
              tracks: tracks,
              added: DateTime.now(),
            ),
            tracks,
          );
    } else {
      final library = ref.read(libraryCollectionsProvider.notifier);
      final playlist = savedPlaylistId(id, source);
      await library.createPlaylistAs(playlist, name);
      await library.addMirroredTracks(playlist, tracks);
      unawaited(_keepCover(library, playlist, collection.cover));
    }
  } catch (error) {
    _log.w('Could not add to the Library: $error');
    if (context.mounted) {
      showAppSnackBar(context, content: Text(l10n.libraryAddFailed));
    }
    return;
  }
  if (context.mounted) {
    showAppSnackBar(context, content: Text(l10n.libraryAdded(name)));
  }
}

/// Takes [collection] out of the Library again. Songs that were downloaded
/// keep their files.
Future<void> removeFromLibrary(
  BuildContext context,
  WidgetRef ref,
  OnlineCollection collection,
) async {
  final l10n = context.l10n;
  if (collection.isAlbum) {
    await ref
        .read(savedAlbumsProvider.notifier)
        .remove(onlineCollectionKey(collection.id, collection.source));
  } else {
    // It may have changed since it was added.
    final yes = await showAppConfirmDialog(
      context,
      title: l10n.collectionDeletePlaylist,
      message: l10n.collectionDeletePlaylistsMessage(1),
      confirmLabel: l10n.dialogDelete,
      destructive: true,
    );
    if (!yes || !context.mounted) return;
    await ref.read(libraryCollectionsProvider.notifier).deletePlaylists([
      savedPlaylistId(collection.id, collection.source),
    ]);
  }
  if (context.mounted) {
    showAppSnackBar(
      context,
      content: Text(l10n.libraryRemoved(collection.name)),
    );
  }
}

/// Gives the playlist the picture it has online. Without one it shows those
/// of its songs.
Future<void> _keepCover(
  LibraryCollectionsNotifier library,
  String playlist,
  String? url,
) async {
  if (url == null || !(Uri.tryParse(url)?.isScheme('https') ?? false)) return;
  try {
    final file = await CoverCacheManager.instance.getSingleFile(url);
    await library.setPlaylistCover(playlist, file.path);
  } catch (error) {
    _log.w('Could not keep the cover of a playlist: ${error.runtimeType}');
  }
}
