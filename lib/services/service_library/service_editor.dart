/// What a person thinks of a song, as their service keeps it.
enum SongRating { none, liked, disliked }

/// A playlist a song can be put into at a service. [holds] tells whether it
/// has the song already.
typedef SongPlace = ({String id, String name, bool holds});

/// How a song stands at a service. The playlists are null where the service
/// does not tell which of them have it.
typedef SongStanding = ({SongRating rating, List<SongPlace>? places});

/// Changes one thing that a person keeps at a service, as they ask for it.
/// Songs and playlists go by what the service itself calls them.
abstract interface class ServiceEditor {
  /// The id of the playlist that has the liked songs, where there is one.
  String? get likedId;

  Future<SongStanding> standing(String song);

  /// Only asked to dislike where `LibraryService.dislikes`.
  Future<void> rate(String song, SongRating rating);

  /// Takes every copy of [song] out of [playlist]. This and what follows is
  /// only asked for where `LibraryService.editsPlaylists`.
  Future<void> takeOut(String playlist, String song);

  Future<void> renamePlaylist(String playlist, String name);

  Future<void> deletePlaylist(String playlist);
}
