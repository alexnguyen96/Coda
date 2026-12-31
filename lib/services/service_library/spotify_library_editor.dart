part of 'spotify_library_client.dart';

/// Changes the library as Spotify's own apps do.
class _SpotifyLibraryEditor implements ServiceEditor {
  const _SpotifyLibraryEditor(this._client);

  final SpotifyLibraryClient _client;

  Future<http.Response> _collection(String path, WireWriter body) =>
      _client._ask(
        'POST',
        '/collection/v2/$path',
        accept: SpotifyLibraryClient._collectionMessage,
        body: body.take(),
      );

  WireWriter _about(String song, [void Function(WireWriter item)? more]) =>
      WireWriter()
        ..text(1, _client._pass.session.user)
        ..text(2, 'collection')
        ..message(3, (item) {
          item.text(1, song);
          more?.call(item);
        });

  @override
  String? get likedId => SpotifyClient.likedId;

  @override
  Future<SongStanding> standing(String song) async {
    final answer = await _collection('contains', _about(song));
    final saved = SpotifyLibraryClient._parse(
      answer,
      // A list of one comes as a number or as a row of bytes.
      (found) => found.flag(1) || found.bytes(1).firstOrNull == 1,
    );
    return (rating: saved ? SongRating.liked : SongRating.none, places: null);
  }

  @override
  Future<void> rate(String song, SongRating rating) =>
      rating == SongRating.liked
      ? _client.writer.addFavorites([song])
      : _collection('write', _about(song, (item) => item.number(3, 1)));

  Future<void> _change(String path, Map<String, Object?> change) =>
      _client._ask(
        'POST',
        '/playlist/v2/$path/changes',
        body: utf8.encode(
          jsonEncode({
            'deltas': [
              {
                'ops': [change],
                'info': {
                  'source': {'client': 'WEBPLAYER'},
                },
              },
            ],
          }),
        ),
      );

  static Map<String, Object?> _without(String uri) => {
    'kind': 'REM',
    'rem': {
      'items': [
        {'uri': uri},
      ],
      // Else it would go by a place in the list.
      'itemsAsKey': true,
    },
  };

  @override
  Future<void> takeOut(String playlist, String song) =>
      _change('playlist/$playlist', _without(song));

  @override
  Future<void> renamePlaylist(String playlist, String name) =>
      _change('playlist/$playlist', _named(name));

  /// Off the person's list is how Spotify deletes one.
  @override
  Future<void> deletePlaylist(String playlist) => _change(
    'user/${_client._user}/rootlist',
    _without('spotify:playlist:$playlist'),
  );
}

Map<String, Object?> _named(String name) => {
  'kind': 'UPDATE_LIST_ATTRIBUTES',
  'updateListAttributes': {
    'newAttributes': {
      'values': {'name': name},
    },
  },
};
