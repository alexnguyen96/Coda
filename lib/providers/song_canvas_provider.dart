import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/player_motion_artwork_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/services/motion_artwork_store.dart';
import 'package:mornye/services/network_stream_quality.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/song_canvases.dart';

/// A song of the player, as its moving cover is looked up.
typedef PlayedSong = ({
  String album,
  String artist,
  String source,
  String title,
  int seconds,
});

/// The song of [item] for [playedSongMotionProvider].
PlayedSong playedSongOf(MediaItem item) => (
  album: item.album ?? '',
  artist: item.artist ?? '',
  source: item.extras?['source']?.toString() ?? '',
  title: item.title,
  seconds: item.duration?.inSeconds ?? 0,
);

/// Finds the canvases. A test gives its own.
final songCanvasesProvider = Provider<SongCanvases>((ref) {
  final container = ref.container;
  final lookup = ref.watch(spotifySongLookupProvider);
  return SongCanvases(
    search: (song) => lookup.about(song, (client, uri) => client.canvasOf(uri)),
    mayLoad: () async =>
        container.read(settingsProvider).streamQualityMobile !=
            AppSettings.streamQualitySaver ||
        !await onMobileData(),
  );
});

/// How long a song plays before its canvas is looked for, so that skipping
/// through a list asks for none.
final songCanvasPauseProvider = Provider<Duration>(
  (_) => const Duration(milliseconds: 800),
);

/// The canvas of a song, for a listener who linked Spotify and wants them.
final songCanvasProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayedSong>((ref, song) {
      final wanted =
          ref.watch(settingsProvider.select((s) => s.songCanvas)) &&
          ref.watch(
            serviceLibraryProvider(
              LibraryService.spotify,
            ).select((state) => state.connected && state.playsSongs),
          );
      if (!wanted) return null;
      final canvases = ref.watch(songCanvasesProvider);
      final wantedSong = (
        title: song.title,
        artist: song.artist,
        isrc: '',
        seconds: song.seconds,
        source: song.source,
      );
      // An answer that is there shows with the song's first picture.
      if (canvases.knows(wantedSong)) return canvases.known(wantedSong);
      return Future<void>.delayed(
        ref.watch(songCanvasPauseProvider),
      ).then((_) => ref.mounted ? canvases.find(wantedSong) : null);
    }, retry: (_, _) => null);

/// What moves in place of the cover while a song plays: the animated cover
/// of its album, or else its canvas. A canvas joins later, as it is looked
/// for online; the still cover shows until then.
final playedSongMotionProvider = Provider.autoDispose
    .family<AsyncValue<MotionArtwork?>, PlayedSong>((ref, song) {
      final own = ref.watch(
        songMotionArtworkProvider((
          album: song.album,
          artist: song.artist,
          source: song.source,
        )),
      );
      if (own.value != null || own.isLoading && !own.hasValue) return own;
      if (!ref.watch(settingsProvider.select((s) => s.motionArtworkEnabled))) {
        return own;
      }
      return AsyncData(ref.watch(songCanvasProvider(song)).value);
    });
