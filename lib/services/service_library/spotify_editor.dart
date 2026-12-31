part of 'spotify_client.dart';

/// Changes the library by the public interface.
class _SpotifyEditor implements ServiceEditor {
  const _SpotifyEditor(this._client);

  final SpotifyClient _client;

  Uri _library(String uri, [String path = '']) =>
      _client._uri('/me/library$path', {'uris': uri});

  Future<http.Response> _do(String method, Uri uri, {Object? body}) async {
    final response = await _client._send(method, uri, body: body);
    final status = response.statusCode;
    if (status >= 200 && status < 300) return response;
    throw SpotifyClient._refusal(status);
  }

  @override
  String? get likedId => SpotifyClient.likedId;

  @override
  Future<SongStanding> standing(String song) async {
    final answer = await _do('GET', _library(song, '/contains'));
    final Object? saved;
    try {
      saved = jsonDecode(answer.body);
    } on FormatException {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    return (
      rating: saved is List && saved.firstOrNull == true
          ? SongRating.liked
          : SongRating.none,
      places: null,
    );
  }

  @override
  Future<void> rate(String song, SongRating rating) =>
      _do(rating == SongRating.liked ? 'PUT' : 'DELETE', _library(song));

  Uri _playlist(String id, [String path = '']) =>
      _client._uri('/playlists/${Uri.encodeComponent(id)}$path');

  @override
  Future<void> takeOut(String playlist, String song) => _do(
    'DELETE',
    _playlist(playlist, '/items'),
    body: {
      'items': [
        {'uri': song},
      ],
    },
  );

  @override
  Future<void> renamePlaylist(String playlist, String name) =>
      _do('PUT', _playlist(playlist), body: {'name': name});

  /// Spotify keeps it for a while, for a person who wants it back.
  @override
  Future<void> deletePlaylist(String playlist) =>
      _do('DELETE', _library('spotify:playlist:$playlist'));
}
