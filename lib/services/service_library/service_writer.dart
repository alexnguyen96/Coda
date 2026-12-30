import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';

/// Adds to the library a person keeps at a service, and never takes anything
/// out of it. Songs, albums and artists go by what the service itself calls
/// them, as the find methods tell.
abstract interface class ServiceWriter {
  /// The songs the person marked as favorites, the last one marked first
  /// where the service tells.
  Future<List<Track>> favorites();

  /// Marks [songs], the last of them as the latest.
  Future<void> addFavorites(List<String> songs);

  /// The service's own [album], or null when it does not have it.
  Future<AlbumOffer?> findAlbum(ServiceAlbum album);

  Future<void> addAlbums(List<String> albums);

  /// What the service calls the artist [name], of whom [song] is one.
  Future<String?> findArtist(String name, {Track? song});

  Future<void> addArtists(List<String> artists);

  /// Makes a private playlist without songs and gives its id.
  Future<String> makePlaylist(String name);

  /// Puts [songs] at the end of a playlist.
  Future<void> addSongs(String playlist, List<String> songs);
}

/// An album a service offers for one looked for, with how many songs it has;
/// 0 when the service does not tell.
typedef AlbumOffer = ({String id, String name, String artist, int count});

/// The one of [offers] that is [album]: of those of its name and artist, that
/// with the most like number of songs. A service has many albums in several
/// editions.
AlbumOffer? closestAlbum(ServiceAlbum album, Iterable<AlbumOffer> offers) {
  final key = albumMatchKey(album.name, album.artist);
  final count = album.tracks.isEmpty ? album.count : album.tracks.length;
  final same = [
    for (final offer in offers)
      if (albumMatchKey(offer.name, offer.artist) == key) offer,
  ];
  if (same.isEmpty) return null;
  // The first is the one the service holds for best.
  int distance(AlbumOffer offer) =>
      count == 0 || offer.count == 0 ? 0 : (offer.count - count).abs();
  return same.reduce((a, b) => distance(b) < distance(a) ? b : a);
}

/// [items] in lists of at most [size].
Iterable<List<T>> inParts<T>(List<T> items, int size) sync* {
  for (var start = 0; start < items.length; start += size) {
    yield items.skip(start).take(size).toList();
  }
}
