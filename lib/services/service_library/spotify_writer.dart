part of 'spotify_client.dart';

/// Writes by the public interface. A sign-in from before Coda asked for this
/// right is refused.
class _SpotifyWriter implements ServiceWriter {
  const _SpotifyWriter(this._client);

  final SpotifyClient _client;

  /// The most one request takes.
  static const _most = 40;

  @override
  Future<List<Track>> favorites() async =>
      await _client.playlistTracks(
        const ServicePlaylist(id: SpotifyClient.likedId, name: ''),
      ) ??
      const [];

  /// Songs, albums and artists alike.
  Future<void> _save(List<String> uris) async {
    for (final part in inParts(uris, _most)) {
      final response = await _client._send(
        'PUT',
        _client._uri('/me/library', {'uris': part.join(',')}),
      );
      final status = response.statusCode;
      if (status < 200 || status >= 300) throw SpotifyClient._refusal(status);
    }
  }

  @override
  Future<void> addFavorites(List<String> songs) => _save(songs);

  @override
  Future<void> addAlbums(List<String> albums) => _save(albums);

  @override
  Future<void> addArtists(List<String> artists) => _save(artists);

  Future<List<Map<String, dynamic>>> _find(String kind, String words) async {
    final answer = await _client._ask(
      'GET',
      _client._uri('/search', {'q': words, 'type': kind, 'limit': '10'}),
    );
    return [
      for (final row in serviceRows(switch (answer['${kind}s']) {
        {'items': final List<dynamic> items} => items,
        _ => null,
      }))
        if (row['id'] is String) row,
    ];
  }

  @override
  Future<AlbumOffer?> findAlbum(ServiceAlbum album) async =>
      closestAlbum(album, [
        for (final row in await _find('album', '${album.name} ${album.artist}'))
          (
            id: 'spotify:album:${row['id']}',
            name: _text(row['name']),
            artist: _names(row['artists']),
            count: row['total_tracks'] is int ? row['total_tracks'] as int : 0,
          ),
      ]);

  @override
  Future<String?> findArtist(String name, {Track? song}) async {
    final key = artistMatchKey(name);
    for (final row in await _find('artist', name)) {
      if (artistMatchKey(_text(row['name'])) == key) {
        return 'spotify:artist:${row['id']}';
      }
    }
    return null;
  }

  @override
  Future<String> makePlaylist(String name) async {
    final made = await _client._ask(
      'POST',
      _client._uri('/me/playlists'),
      body: {'name': name, 'public': false},
    );
    final id = made['id'];
    if (id is! String) throw const ServiceException(ServiceProblem.unexpected);
    return id;
  }

  @override
  Future<void> addSongs(String playlist, List<String> songs) async {
    for (final part in inParts(songs, 100)) {
      await _client._ask(
        'POST',
        _client._uri('/playlists/${Uri.encodeComponent(playlist)}/items'),
        body: {'uris': part},
      );
    }
  }
}
