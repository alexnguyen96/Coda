import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/playing_playlist_provider.dart';
import 'package:mornye/services/heard_songs.dart';

final _heardSongsProvider = StreamProvider.autoDispose<List<MediaItem>>(
  (ref) => ref.watch(musicPlayerRuntimeProvider).heardSongsEvents(),
);

/// The songs over the next one on the queue page: an album's in its own
/// order, a playlist's as they were heard. Another device tells only its
/// queue, whose songs before the current one stand for it.
final queueHistoryProvider = Provider.autoDispose<QueueHistory>((ref) {
  final queue = ref.watch(playQueueProvider).value ?? const <MediaItem>[];
  final index = ref.watch(currentQueueIndexProvider);
  if (ref.watch(activeRemotePlaybackProvider) != null) {
    return (
      songs: index > 0 && index < queue.length
          ? queue.sublist(0, index)
          : const [],
      ordered: true,
    );
  }
  // The player knows its queue best; these tell when to ask it again.
  ref
    ..watch(_heardSongsProvider)
    ..watch(currentMediaItemProvider.select((s) => s.value?.id))
    ..watch(playbackStateProvider.select((s) => s.value?.shuffleMode));
  final playlist = ref.watch(playingPlaylistProvider) != null;
  return ref
          .watch(musicPlayerRuntimeProvider)
          .handler
          ?.queueHistory(playlist: playlist) ??
      (songs: const [], ordered: false);
});
