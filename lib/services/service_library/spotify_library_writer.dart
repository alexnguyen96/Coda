part of 'spotify_library_client.dart';

/// Saves songs and albums and follows artists as Spotify's own apps do.
class _SpotifyLibraryWriter implements ServiceWriter {
  const _SpotifyLibraryWriter(this._client);

  final SpotifyLibraryClient _client;

  /// How many songs of an album or an artist are looked for until one leads
  /// to it.
  static const _tries = 3;

  @override
  Future<List<Track>> favorites() async =>
      _client._tracks(await _client._saved('track'));

  /// Songs and albums are kept together, artists by themselves. Each is
  /// saved a second after the one before, as the time is their order.
  Future<void> _save(String set, List<String> uris) async {
    for (final part in inParts(uris, 50)) {
      final now = _client._now().millisecondsSinceEpoch ~/ 1000;
      final body = WireWriter()
        ..text(1, _client._pass.session.user)
        ..text(2, set);
      for (final (index, uri) in part.indexed) {
        body.message(3, (item) {
          item
            ..text(1, uri)
            ..number(2, now - part.length + 1 + index);
        });
      }
      await _client._ask(
        'POST',
        '/collection/v2/write',
        accept: SpotifyLibraryClient._collectionMessage,
        body: body.take(),
      );
    }
  }

  @override
  Future<void> addFavorites(List<String> songs) => _save('collection', songs);

  @override
  Future<void> addAlbums(List<String> albums) => _save('collection', albums);

  @override
  Future<void> addArtists(List<String> artists) => _save('artist', artists);

  /// What Spotify tells of the songs that [words] find.
  Future<List<WireMessage>> _songs(String words) async {
    final uris = await _client._search(words);
    final found = await _client._about(_Kind.track, uris);
    return [for (final uri in uris) ?found[uri]];
  }

  @override
  Future<AlbumOffer?> findAlbum(ServiceAlbum album) async {
    // Only songs can be looked for, and each names its album.
    final words = album.tracks.isEmpty
        ? ['${album.name} ${album.artist}']
        : [
            for (final track in album.tracks.take(_tries))
              '${track.name} ${track.artistName}',
          ];
    final key = albumMatchKey(album.name, album.artist);
    for (final text in words) {
      final uris = {
        for (final song in await _songs(text))
          if (song.message(3) case final of
              when albumMatchKey(
                    of.text(2),
                    SpotifyLibraryClient._names(of.messages(3)),
                  ) ==
                  key)
            if (spotifyId(of.bytes(1)) case final id?) 'spotify:album:$id',
      };
      if (uris.isEmpty) continue;
      final found = await _client._about(_Kind.album, uris);
      final closest = closestAlbum(album, [
        for (final uri in uris)
          if (found[uri] case final about?)
            (
              id: uri,
              name: about.text(2),
              artist: SpotifyLibraryClient._names(about.messages(3)),
              count: [
                for (final disc in about.messages(11)) ...disc.messages(3),
              ].length,
            ),
      ]);
      if (closest != null) return closest;
    }
    return null;
  }

  @override
  Future<String?> findArtist(String name, {Track? song}) async {
    final key = artistMatchKey(name);
    for (final words in [
      if (song != null) '${song.name} ${song.artistName}',
      name,
    ]) {
      for (final found in await _songs(words)) {
        for (final artist in found.messages(4)) {
          if (artistMatchKey(artist.text(2)) != key) continue;
          if (spotifyId(artist.bytes(1)) case final id?) {
            return 'spotify:artist:$id';
          }
        }
      }
    }
    return null;
  }

  @override
  Future<String> makePlaylist(String name) async {
    final uri = await _make(name);
    await _show(uri);
    return uri.split(':').last;
  }

  /// The address of a new playlist, which is on no list yet.
  Future<String> _make(String name) async {
    final made = await _client._write('/playlist/v2/playlist', {
      'ops': [_named(name)],
    });
    final uri = made['uri'];
    if (uri is! String || !SpotifyLibraryClient._isPlaylist(uri)) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    return uri;
  }

  Future<void> _add(
    String path,
    List<String> uris, {
    required bool last,
  }) async {
    final time = '${_client._now().millisecondsSinceEpoch}';
    await _client._ask(
      'POST',
      path,
      body: utf8.encode(
        jsonEncode({
          'deltas': [
            {
              'ops': [
                {
                  'kind': 'ADD',
                  'add': {
                    'items': [
                      for (final uri in uris)
                        {
                          'uri': uri,
                          'attributes': {
                            'timestamp': time,
                            // Only a playlist can be shown to others.
                            if (!last) 'public': false,
                          },
                        },
                    ],
                    last ? 'addLast' : 'addFirst': true,
                  },
                },
              ],
              'info': {
                'source': {'client': 'WEBPLAYER'},
              },
            },
          ],
        }),
      ),
    );
  }

  Future<void> _show(String uri) => _add(
    '/playlist/v2/user/${_client._user}/rootlist/changes',
    [uri],
    last: false,
  );

  @override
  Future<void> addSongs(String playlist, List<String> songs) async {
    for (final part in inParts(songs, 100)) {
      await _add('/playlist/v2/playlist/$playlist/changes', part, last: true);
    }
  }
}
