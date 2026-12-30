import 'package:audio_service/audio_service.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/utils/stream_source.dart';

/// A song wherever it plays from, by what everyone calls it.
typedef WantedSong = ({
  String title,
  String artist,
  String isrc,

  /// Zero while it is not known.
  int seconds,

  /// Where it plays from, which may name the song at Spotify.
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

/// Knows which song at Spotify a song of the player is, for what Spotify
/// tells about songs.
class SpotifySongLookup {
  SpotifySongLookup(this.talk);

  /// Lets a conversation with Spotify run as the linked account.
  final Future<T> Function<T>(
    Future<T> Function(SpotifyLibraryClient client) use,
  )
  talk;

  /// How much longer or shorter a song found by its name may be.
  static const _closeEnough = 5;
  static const _kept = 300;

  final _uris = <String, String?>{};

  /// The address of the [song] at Spotify, null when it does not have it.
  Future<String?> addressOf(WantedSong song) =>
      about(song, (_, uri) async => uri);

  /// What [read] finds for the [song] at Spotify; null when Spotify does not
  /// have it.
  Future<T?> about<T>(
    WantedSong song,
    Future<T?> Function(SpotifyLibraryClient client, String uri) read,
  ) => talk((client) async {
    final uri = await _uriOf(client, song);
    return uri == null ? null : await read(client, uri);
  });

  Future<String?> _uriOf(SpotifyLibraryClient client, WantedSong song) async {
    final key = '${song.title}\n${song.artist}\n${song.isrc}\n${song.source}';
    if (_uris.containsKey(key)) return _uris[key];
    final track = Track(
      id: parseStreamSource(song.source)?.trackId ?? '',
      name: song.title,
      artistName: song.artist,
      albumName: '',
      isrc: song.isrc.isEmpty ? null : song.isrc,
      duration: song.seconds,
    );
    var uri = SpotifySongs.uriOf(track);
    if (uri == null) {
      if (song.title.isEmpty || song.artist.isEmpty) return null;
      uri = (await client.find([track])).single;
      final length = uri == null ? null : client.lengthOf(uri)?.inSeconds;
      if (song.seconds > 0 &&
          length != null &&
          (length - song.seconds).abs() > _closeEnough) {
        uri = null;
      }
    }
    _uris[key] = uri;
    if (_uris.length > _kept) _uris.remove(_uris.keys.first);
    return uri;
  }
}
