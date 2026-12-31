part of 'youtube_music_client.dart';

/// Changes thumbs and playlists as the menus of the website do.
class _YouTubeMusicEditor implements ServiceEditor {
  const _YouTubeMusicEditor(this._client);

  final YouTubeMusicClient _client;

  static const _ratings = {
    'LIKE': SongRating.liked,
    'DISLIKE': SongRating.disliked,
    'INDIFFERENT': SongRating.none,
  };

  @override
  String? get likedId => YouTubeMusicClient.likedId;

  @override
  Future<SongStanding> standing(String song) async {
    final (page, menu) = await (
      _client._do('next', {'videoId': song, 'isAudioOnly': true}),
      _client._do('playlist/get_add_to_playlist', {
        'videoIds': [song],
      }),
    ).wait;
    final thumbs = partsCalled('likeButtonRenderer', page).where(
      (button) => partAt<String>(button, const ['target', 'videoId']) == song,
    );
    return (
      rating: _ratings[thumbs.firstOrNull?['likeStatus']] ?? SongRating.none,
      places: [
        for (final option in partsCalled('playlistAddToOptionRenderer', menu))
          if (option['playlistId'] case final String id
              when id != YouTubeMusicClient.likedId)
            (
              id: id,
              name: pageText(option['title']),
              holds: option['containsSelectedVideos'] == 'ALL',
            ),
      ],
    );
  }

  @override
  Future<void> rate(String song, SongRating rating) => _client._do(
    switch (rating) {
      SongRating.liked => 'like/like',
      SongRating.disliked => 'like/dislike',
      SongRating.none => 'like/removelike',
    },
    {
      'target': {'videoId': song},
    },
  );

  @override
  Future<void> takeOut(String playlist, String song) =>
      _client._edit(playlist, [
        {'action': 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID', 'removedVideoId': song},
      ]);

  @override
  Future<void> renamePlaylist(String playlist, String name) =>
      _client._edit(playlist, [
        {
          'action': 'ACTION_SET_PLAYLIST_NAME',
          'playlistName': YouTubeMusicClient._title(name),
        },
      ]);

  @override
  Future<void> deletePlaylist(String playlist) =>
      _client._do('playlist/delete', {'playlistId': playlist});
}
