import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/hidden_songs.dart';

export 'package:mornye/services/hidden_songs.dart' show HiddenSong;

/// The store the player reads too.
final hiddenSongStoreProvider = Provider<HiddenSongStore>(
  (ref) => ref.watch(musicPlayerRuntimeProvider).dependencies.hiddenSongs,
);

/// The songs lists and Autoplay skip, the one hidden last first.
final hiddenSongsProvider =
    NotifierProvider<HiddenSongsNotifier, List<HiddenSong>>(
      HiddenSongsNotifier.new,
    );

class HiddenSongsNotifier extends Notifier<List<HiddenSong>> {
  @override
  List<HiddenSong> build() {
    final store = ref.watch(hiddenSongStoreProvider);
    void changed() => state = store.songs;
    store.addListener(changed);
    ref.onDispose(() => store.removeListener(changed));
    store.load();
    return store.songs;
  }

  /// Hides [song]; it leaves the queue, and stops when it plays now.
  Future<void> hide(HiddenSong song) async {
    final controller = ref.read(musicPlayerControllerProvider);
    await ref.read(hiddenSongStoreProvider).hide(song);
    await controller.songHidden(song);
  }

  Future<void> show(HiddenSong song) =>
      ref.read(hiddenSongStoreProvider).show(song);
}

/// Whether the song of this title and artist is hidden.
final songHiddenProvider = Provider.autoDispose
    .family<bool, ({String title, String artist})>((ref, song) {
      ref.watch(hiddenSongsProvider);
      return ref.watch(hiddenSongStoreProvider).hides(song.title, song.artist);
    });

/// Where [songs] start in a new order, past the hidden ones.
int shuffleStartOf<T>(
  WidgetRef ref,
  List<T> songs,
  (String title, String artist) Function(T song) name,
) {
  final store = ref.read(hiddenSongStoreProvider);
  return HiddenSongStore.shuffleStartWhere(songs.length, (index) {
    final (title, artist) = name(songs[index]);
    return !store.hides(title, artist);
  });
}
