import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/catalog_playback.dart';
import 'package:mornye/models/recognized_song.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/music_recognition_provider.dart';
import 'package:mornye/providers/playback_provider.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/services/music_recognition_library.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/track_detail_actions.dart';

/// Plays a song another service told of: from the Library when it is there,
/// else online, or downloads it, as a tap on a song does ([songTapStreamsProvider]).
/// One of a [queue], at [queueIndex], goes on with it where it plays online.
Future<void> openFoundSong(
  BuildContext context,
  WidgetRef ref,
  Track song, {
  List<Track>? queue,
  int queueIndex = 0,
}) async {
  if (queue != null && ref.read(songTapStreamsProvider)) {
    return playCatalogSong(
      context,
      ref,
      song,
      queue: queue,
      queueIndex: queueIndex,
    );
  }
  final library = ref.read(recognitionLibraryProvider);
  RecognitionLibraryMatch? match;
  try {
    match = await findRecognizedSong(
      RecognizedSong(
        title: song.name,
        artist: song.artistName,
        isrc: song.isrc,
        recognizedAt: DateTime.now(),
      ),
      library,
    );
  } on Object {
    // A Library that cannot be read right now has no song to play.
  }
  if (!context.mounted) return;
  if (match != null) {
    try {
      await ref
          .read(playbackProvider.notifier)
          .playLocalPath(
            path: match.path,
            title: match.title,
            artist: match.artist,
            album: match.album,
            coverUrl: match.coverUrl.isNotEmpty
                ? match.coverUrl
                : song.coverUrl ?? '',
          );
    } on Object catch (error) {
      if (context.mounted) showCannotOpenFileSnackBar(context, error);
    }
    return;
  }
  // Without its number in a catalog another song of that name could come:
  // Search shows what there is.
  if (song.id.isEmpty) {
    ShellNavigationService.requestSearch(
      query: '${song.artistName} ${song.name}',
    );
    return;
  }
  if (ref.read(songTapStreamsProvider)) {
    return playCatalogSong(context, ref, song);
  }
  await downloadSingleTrack(context, ref, song);
}
