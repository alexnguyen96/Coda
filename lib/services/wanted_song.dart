import 'package:audio_service/audio_service.dart';

/// A song wherever it plays from, by what everyone calls it.
typedef WantedSong = ({
  String title,
  String artist,
  String isrc,

  /// Zero while it is not known.
  int seconds,

  /// Where it plays from, which may name the song at a service.
  String source,
});

/// What everyone calls the song of the player's [item].
WantedSong wantedSongOf(MediaItem item) {
  final tags = item.extras?['displayMetadata'];
  final isrc = tags is Map ? tags['isrc'] : null;
  return (
    title: item.title,
    artist: item.artist ?? '',
    isrc: isrc?.toString().trim() ?? '',
    seconds: item.duration?.inSeconds ?? 0,
    source: item.extras?['source']?.toString() ?? item.id,
  );
}
