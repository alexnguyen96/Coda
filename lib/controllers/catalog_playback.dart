import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/local_playback.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/collection_track_files_provider.dart';
import 'package:mornye/providers/hidden_songs_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/playback_provider.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/widgets/app_snack_bar.dart';

/// Plays [track], a song found online, where [songsStreamProvider] allows it:
/// the copy on this device when there is one, else over the internet. A song
/// that no source has says so by itself (see `PlaybackFeedback`).
///
/// With [queue], the album or playlist holding [track] at [queueIndex], the
/// rest of the list follows it.
Future<void> playCatalogSong(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  List<Track>? queue,
  int queueIndex = 0,
}) async {
  final playback = ref.read(playbackProvider.notifier);
  if (await playLocalIfAvailable(
    context,
    ref,
    track,
    queue: queue,
    queueIndex: queueIndex,
  )) {
    return;
  }
  final follows =
      queue != null &&
      queueIndex >= 0 &&
      queueIndex < queue.length &&
      queue[queueIndex].id == track.id;
  try {
    await playback.playTrackList(
      follows ? queue : [track],
      startIndex: follows ? queueIndex : 0,
      stream: true,
    );
  } catch (error) {
    if (context.mounted) showCannotOpenFileSnackBar(context, error);
  }
}

/// Plays all of [tracks], an album or playlist found online, from its first
/// song or in a new order; what has no file here over the internet, where
/// [songsStreamProvider] allows it.
Future<void> playCatalogList(
  BuildContext context,
  WidgetRef ref,
  List<Track> tracks, {
  bool shuffle = false,
}) async {
  if (tracks.isEmpty) return;
  final playback = ref.read(playbackProvider.notifier);
  try {
    await ref.read(musicPlayerControllerProvider).setShuffle(shuffle);
    await playback.playTrackList(
      tracks,
      startIndex: shuffle
          ? shuffleStartOf(
              ref,
              tracks,
              (track) => (track.name, track.artistName),
            )
          : 0,
      stream: true,
    );
  } catch (error) {
    if (context.mounted) showCannotOpenFileSnackBar(context, error);
  }
}

/// What the queue takes for [tracks]: their files, and the others too where
/// songs can stream.
Future<List<PlayableMedia>> catalogQueueMedia(
  WidgetRef ref,
  List<Track> tracks,
) => resolveCollectionTrackFiles(
  ref.read(playbackProvider.notifier),
  tracks,
  stream: streamsOnThisDevice(ref),
);

/// Whether a song without a file can play now. A paired device that plays in
/// this one's place cannot ask this one's extensions.
bool streamsOnThisDevice(WidgetRef ref) =>
    ref.read(songsStreamProvider) &&
    ref.read(musicPlayerControllerProvider).pickTarget == null;
