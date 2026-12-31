part of 'apple_music_client.dart';

/// Rates songs as Apple's documented interface does. It has no way to take
/// anything out of a playlist.
class _AppleMusicEditor implements ServiceEditor {
  const _AppleMusicEditor(this._client);

  final AppleMusicClient _client;

  Uri _rating(String song) =>
      _client._uri('/me/ratings/songs/${Uri.encodeComponent(song)}');

  /// Apple does not tell which it is.
  @override
  String? get likedId => null;

  @override
  Future<SongStanding> standing(String song) async {
    final answer = await _client._ask('GET', _rating(song));
    final row = serviceRows(answer?['data']).firstOrNull;
    return (
      rating: switch (row == null ? null : _attributes(row)['value']) {
        final num value when value > 0 => SongRating.liked,
        final num value when value < 0 => SongRating.disliked,
        _ => SongRating.none,
      },
      places: null,
    );
  }

  @override
  Future<void> rate(String song, SongRating rating) async {
    if (rating == SongRating.none) {
      await _client._ask('DELETE', _rating(song));
      return;
    }
    final done = await _client._ask(
      'PUT',
      _rating(song),
      body: {
        'type': 'rating',
        'attributes': {'value': rating == SongRating.liked ? 1 : -1},
      },
    );
    if (done == null) {
      throw const ServiceException(ServiceProblem.unexpected, 404);
    }
  }

  @override
  Future<void> takeOut(String playlist, String song) => _unknown();

  @override
  Future<void> renamePlaylist(String playlist, String name) => _unknown();

  @override
  Future<void> deletePlaylist(String playlist) => _unknown();

  static Never _unknown() =>
      throw const ServiceException(ServiceProblem.refused);
}
