part of 'youtube_music_client.dart';

/// Gives thumbs up, follows artists and fills playlists as the website does.
class _YouTubeMusicWriter implements ServiceWriter {
  const _YouTubeMusicWriter(this._client);

  final YouTubeMusicClient _client;

  /// How many albums of one name are looked at for the edition meant.
  static const _editions = 3;

  Future<PagePart> _do(String path, Map<String, Object?> body) async =>
      await _client._ask(path, body) ??
      (throw const ServiceException(ServiceProblem.unexpected, 404));

  @override
  Future<List<Track>> favorites() async =>
      await _client.playlistTracks(
        const ServicePlaylist(id: YouTubeMusicClient.likedId, name: ''),
      ) ??
      const [];

  @override
  Future<void> addFavorites(List<String> songs) async {
    // One after the other, as the time of the thumb is the order.
    for (final song in songs) {
      await _do('like/like', {
        'target': {'videoId': song},
      });
    }
  }

  @override
  Future<AlbumOffer?> findAlbum(ServiceAlbum album) async {
    final answer = await _client._search(
      '${album.name} ${album.artist}',
      YouTubeMusicClient._only.albums,
    );
    final key = albumMatchKey(album.name, album.artist);
    final same = [
      for (final entry in PageEntry.all(answer))
        if (entry.isAlbum &&
            albumMatchKey(entry.name, entry.artists.names) == key)
          if (entry.list case final list?) (entry: entry, list: list),
    ].take(_editions).toList();
    return closestAlbum(album, [
      for (final (:entry, :list) in same)
        (
          id: list,
          name: entry.name,
          artist: entry.artists.names,
          count: same.length < 2
              ? 0
              : PageHeader.of(
                      await _client._ask('browse', {'browseId': entry.id}),
                    )?.songs ??
                    0,
        ),
    ]);
  }

  /// An album is saved with a thumb up for the list behind it.
  @override
  Future<void> addAlbums(List<String> albums) async {
    for (final list in albums) {
      await _do('like/like', {
        'target': {'playlistId': list},
      });
    }
  }

  @override
  Future<String?> findArtist(String name, {Track? song}) async {
    final key = artistMatchKey(name);
    final answer = await _client._search(
      name,
      YouTubeMusicClient._only.artists,
    );
    return PageEntry.all(answer)
        .where((entry) => entry.isArtist && artistMatchKey(entry.name) == key)
        .firstOrNull
        ?.id;
  }

  @override
  Future<void> addArtists(List<String> artists) async {
    for (final artist in artists) {
      await _do('subscription/subscribe', {
        'channelIds': [artist],
      });
    }
  }

  @override
  Future<String> makePlaylist(String name) async {
    // These two are not allowed in a name.
    final title = name.replaceAll(RegExp('[<>]'), '').trim();
    final made = await _do('playlist/create', {
      'title': title.isEmpty ? LibraryService.youtubeMusic.label : title,
      'privacyStatus': 'PRIVATE',
    });
    final id = made['playlistId'];
    if (id is! String || id.isEmpty) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    return id;
  }

  @override
  Future<void> addSongs(String playlist, List<String> songs) async {
    for (final part in inParts(songs, 50)) {
      final done = await _do('browse/edit_playlist', {
        'playlistId': playlist,
        'actions': [
          for (final song in part)
            {
              'action': 'ACTION_ADD_VIDEO',
              'addedVideoId': song,
              'dedupeOption': 'DEDUPE_OPTION_SKIP',
            },
        ],
      });
      final status = done['status'];
      if (status != null && status != 'STATUS_SUCCEEDED') {
        throw const ServiceException(ServiceProblem.unexpected);
      }
    }
  }
}
