part of 'apple_music_client.dart';

/// Adds to the library and marks favorites as Apple's documented interface
/// does. Artists are only ever marked: those of the library are the ones
/// there is music of.
class _AppleMusicWriter implements ServiceWriter {
  const _AppleMusicWriter(this._client);

  final AppleMusicClient _client;

  /// Every one stands in the address.
  static const _most = 50;

  @override
  Future<List<Track>> favorites() async {
    final rows = await _client._all(
      _client._uri('/me/library/playlists', {'limit': '100', 'extend': 'tags'}),
    );
    for (final row in rows) {
      final about = _attributes(row);
      if (row['id'] case final String id
          when AppleMusicClient._isFavouriteSongs(about)) {
        return await _client.playlistTracks(
              ServicePlaylist(id: id, name: ''),
            ) ??
            const [];
      }
    }
    return const [];
  }

  Future<void> _add(String to, String kind, List<String> ids) async {
    for (final part in inParts(ids, _most)) {
      final done = await _client._ask(
        'POST',
        _client._uri('/me/$to', {'ids[$kind]': part.join(',')}),
      );
      if (done == null) {
        throw const ServiceException(ServiceProblem.unexpected, 404);
      }
    }
  }

  @override
  Future<void> addFavorites(List<String> songs) =>
      _add('favorites', 'songs', songs);

  @override
  Future<void> addAlbums(List<String> albums) =>
      _add('library', 'albums', albums);

  @override
  Future<void> addArtists(List<String> artists) =>
      _add('favorites', 'artists', artists);

  static Iterable<AlbumOffer> _offers(Iterable<Map<String, dynamic>> rows) => [
    for (final row in rows)
      if (row['id'] case final String id)
        (
          id: id,
          name: _text(_attributes(row)['name']),
          artist: _text(_attributes(row)['artistName']),
          count: _whole(_attributes(row)['trackCount']) ?? 0,
        ),
  ];

  @override
  Future<AlbumOffer?> findAlbum(ServiceAlbum album) async {
    final country = await _client._storefront();
    final codes = {
      for (final track in album.tracks) ?AppleMusicClient._codeOf(track),
    }.take(5);
    if (codes.isNotEmpty) {
      final answer = await _client._ask(
        'GET',
        _client._uri('/catalog/$country/songs', {
          'filter[isrc]': codes.join(','),
          'include': 'albums',
        }),
      );
      final found = closestAlbum(
        album,
        _offers([
          for (final song in serviceRows(answer?['data']))
            ...serviceRows(AppleMusicClient._relation(song, 'albums')?['data']),
        ]),
      );
      if (found != null) return found;
    }
    return closestAlbum(
      album,
      _offers(await _find(country, 'albums', '${album.name} ${album.artist}')),
    );
  }

  Future<Iterable<Map<String, dynamic>>> _find(
    String country,
    String kind,
    String words,
  ) async {
    final answer = await _client._ask(
      'GET',
      _client._uri('/catalog/$country/search', {
        'term': words,
        'types': kind,
        'limit': '10',
      }),
    );
    return serviceRows(switch (answer?['results']) {
      final Map<String, dynamic> results => switch (results[kind]) {
        {'data': final List<dynamic> rows} => rows,
        _ => null,
      },
      _ => null,
    });
  }

  @override
  Future<String?> findArtist(String name, {Track? song}) async {
    final key = artistMatchKey(name);
    final country = await _client._storefront();
    for (final row in await _find(country, 'artists', name)) {
      if (row['id'] case final String id
          when artistMatchKey(_text(_attributes(row)['name'])) == key) {
        return id;
      }
    }
    return null;
  }

  @override
  Future<String> makePlaylist(String name) async {
    final made = await _client._ask(
      'POST',
      _client._uri('/me/library/playlists'),
      body: {
        'attributes': {'name': name},
      },
    );
    final id = serviceRows(made?['data']).firstOrNull?['id'];
    if (id is! String) throw const ServiceException(ServiceProblem.unexpected);
    return id;
  }

  @override
  Future<void> addSongs(String playlist, List<String> songs) async {
    for (final part in inParts(songs, 100)) {
      final done = await _client._ask(
        'POST',
        _client._uri(
          '/me/library/playlists/${Uri.encodeComponent(playlist)}/tracks',
        ),
        body: {
          'data': [
            for (final id in part) {'id': id, 'type': 'songs'},
          ],
        },
      );
      if (done == null) {
        throw const ServiceException(ServiceProblem.unexpected, 404);
      }
    }
  }
}
