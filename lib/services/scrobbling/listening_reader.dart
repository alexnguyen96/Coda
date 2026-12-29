/// The spans a listening service counts top lists over.
enum ListeningPeriod { month, quarter, halfYear, overall }

/// [match] is how alike an artist is to the one asked about, up to 1.
typedef ListeningArtist = ({String name, int plays, double match});
typedef ListeningAlbum = ({
  String name,
  String artist,
  String? image,
  int plays,
});
typedef ListeningTrack = ({
  String name,
  String artist,
  String album,
  String? image,
  int plays,
});

/// Reads what a listening service tells about a listener, and about music
/// that is alike. Nothing is written.
abstract interface class ListeningReader {
  Future<List<ListeningArtist>> topArtists(
    String user, {
    required ListeningPeriod period,
    int limit,
  });

  Future<List<ListeningAlbum>> topAlbums(
    String user, {
    required ListeningPeriod period,
    int limit,
  });

  Future<List<ListeningTrack>> topTracks(
    String user, {
    required ListeningPeriod period,
    int limit,
  });

  /// The latest listens, or those between [from] and [to], the newest first.
  Future<List<ListeningTrack>> recentTracks(
    String user, {
    DateTime? from,
    DateTime? to,
    int limit,
  });

  /// Songs the service itself picked for [user]; none where it does not.
  Future<List<ListeningTrack>> suggestedTracks(String user);

  Future<List<ListeningArtist>> similarArtists(String artist, {int limit});

  /// The best known albums of [artist]; none where the service cannot tell.
  Future<List<ListeningAlbum>> albumsOf(String artist, {int limit});

  Future<List<ListeningTrack>> similarTracks(
    String track,
    String artist, {
    int limit,
  });

  /// What everyone plays most right now.
  Future<List<ListeningTrack>> chartTracks({int limit});

  void close();
}
