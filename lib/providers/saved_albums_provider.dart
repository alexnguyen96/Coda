import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/saved_albums_store.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SavedAlbums');

final savedAlbumsStoreProvider = Provider<SavedAlbumsStore>(
  (ref) => SavedAlbumsStore(),
);

/// The albums found online that the person added to the Library, the newest
/// first. Empty until they are read.
final savedAlbumsProvider =
    NotifierProvider<SavedAlbumsNotifier, List<SavedAlbum>>(
      SavedAlbumsNotifier.new,
    );

class SavedAlbumsNotifier extends Notifier<List<SavedAlbum>> {
  SavedAlbumsStore get _store => ref.read(savedAlbumsStoreProvider);

  /// The changes, one after the other.
  Future<void> _last = Future.value();

  @override
  List<SavedAlbum> build() {
    _after(_reload);
    return const [];
  }

  Future<void> _after(Future<void> Function() change) {
    final next = _last.then((_) => change());
    _last = next.catchError((Object error) {
      _log.w('The saved albums could not be read or changed: $error');
    });
    return next;
  }

  Future<void> _reload() async {
    final albums = await _store.albums();
    if (ref.mounted) state = List.unmodifiable(albums);
  }

  Future<void> save(SavedAlbum album, List<Track> tracks) => _after(() async {
    await _store.save(album, tracks);
    await _reload();
  });

  Future<void> remove(String key) => _after(() async {
    await _store.remove(key);
    await _reload();
  });

  Future<List<Track>> tracks(String key) => _store.tracks(key);

  Future<void> restoreFromBackup(String saved) => _after(() async {
    await _store.restoreFromBackup(saved);
    await _reload();
  });
}

/// Whether the online album with an id, from a source, is in the Library:
/// added here, or kept at a service whose library is.
final albumSavedProvider = Provider.autoDispose
    .family<bool, ({String id, String? source})>((ref, album) {
      final key = onlineCollectionKey(album.id, album.source);
      if (ref.watch(
        savedAlbumsProvider.select(
          (albums) => albums.any((saved) => saved.key == key),
        ),
      )) {
        return true;
      }
      final service = LibraryService.of(album.id);
      return service != null &&
          ref.watch(
            serviceLibraryProvider(service).select(
              (s) => s.library.albums.any((saved) => saved.id == album.id),
            ),
          );
    });
