import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/utils/request_pace.dart';

/// The spans Last.fm counts top lists over.
enum LastfmPeriod {
  month('1month'),
  quarter('3month'),
  halfYear('6month'),
  overall('overall');

  const LastfmPeriod(this.value);

  final String value;
}

typedef LastfmArtistRow = ({String name, int plays, double match});
typedef LastfmAlbumRow = ({
  String name,
  String artist,
  String? image,
  int plays,
});
typedef LastfmTrackRow = ({
  String name,
  String artist,
  String album,
  String? image,
  int plays,
});

/// Reads what Last.fm tells anyone who has an API key: the listens of a
/// public profile, the charts, and what is alike. Nothing is written, so no
/// request is signed and no session goes with it.
class LastfmReader {
  LastfmReader({required this.apiKey, http.Client? client, RequestPace? pace})
    : _client = client ?? http.Client(),
      _pace = pace ?? RequestPace(const Duration(milliseconds: 210));

  final String apiKey;
  final http.Client _client;

  /// Last.fm asks for no more than about five requests a second.
  final RequestPace _pace;

  /// Several shelves start from the same top list, which is asked for once.
  final _answers = <String, Future<Map<String, dynamic>>>{};

  Future<Map<String, dynamic>> _get(
    String method,
    Map<String, String> parameters,
  ) {
    final query = {
      ...parameters,
      'method': method,
      'api_key': apiKey,
      'format': 'json',
    };
    final uri = Uri.https(LastfmServer.lastfm.apiHost, '/2.0/', query);
    final key = uri.query;
    final known = _answers[key];
    if (known != null) return known;
    final answer = _pace.run(() => _ask(uri));
    _answers[key] = answer;
    // A failure is not worth keeping: the next shelf tries again.
    unawaited(
      answer.then<void>((_) {}, onError: (Object _) => _answers.remove(key)),
    );
    return answer;
  }

  Future<Map<String, dynamic>> _ask(Uri uri) async {
    final response = await _client
        .get(uri)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 429) throw const LastfmException(29);
    if (response.statusCode >= 500) throw const LastfmException(16);
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid Last.fm response');
    }
    if (decoded['error'] case final num code) {
      throw LastfmException(code.toInt());
    }
    return decoded;
  }

  Future<List<LastfmArtistRow>> topArtists(
    String user, {
    required LastfmPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettopartists', {
      'user': user,
      'period': period.value,
      'limit': '$limit',
    });
    return _artists(answer['topartists']);
  }

  Future<List<LastfmAlbumRow>> topAlbums(
    String user, {
    required LastfmPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettopalbums', {
      'user': user,
      'period': period.value,
      'limit': '$limit',
    });
    return _albums(answer['topalbums']);
  }

  Future<List<LastfmTrackRow>> topTracks(
    String user, {
    required LastfmPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettoptracks', {
      'user': user,
      'period': period.value,
      'limit': '$limit',
    });
    return _tracks(answer['toptracks']);
  }

  /// The latest listens, or those between [from] and [to]. A song playing
  /// right now has no time yet and is among them.
  Future<List<LastfmTrackRow>> recentTracks(
    String user, {
    DateTime? from,
    DateTime? to,
    int limit = 200,
  }) async {
    final answer = await _get('user.getrecenttracks', {
      'user': user,
      'limit': '$limit',
      'from': ?_seconds(from),
      'to': ?_seconds(to),
    });
    return _tracks(answer['recenttracks']);
  }

  Future<List<LastfmTrackRow>> lovedTracks(
    String user, {
    int limit = 50,
  }) async {
    final answer = await _get('user.getlovedtracks', {
      'user': user,
      'limit': '$limit',
    });
    return _tracks(answer['lovedtracks']);
  }

  Future<List<LastfmArtistRow>> similarArtists(
    String artist, {
    int limit = 20,
  }) async {
    final answer = await _get('artist.getsimilar', {
      'artist': artist,
      'autocorrect': '1',
      'limit': '$limit',
    });
    return _artists(answer['similarartists']);
  }

  Future<List<LastfmAlbumRow>> albumsOf(String artist, {int limit = 3}) async {
    final answer = await _get('artist.gettopalbums', {
      'artist': artist,
      'autocorrect': '1',
      'limit': '$limit',
    });
    return _albums(answer['topalbums']);
  }

  Future<List<LastfmTrackRow>> similarTracks(
    String track,
    String artist, {
    int limit = 12,
  }) async {
    final answer = await _get('track.getsimilar', {
      'track': track,
      'artist': artist,
      'autocorrect': '1',
      'limit': '$limit',
    });
    return _tracks(answer['similartracks']);
  }

  Future<List<LastfmTrackRow>> chartTracks({int limit = 30}) async {
    final answer = await _get('chart.gettoptracks', {'limit': '$limit'});
    return _tracks(answer['tracks']);
  }

  void close() => _client.close();
}

String? _seconds(DateTime? time) =>
    time == null ? null : '${time.toUtc().millisecondsSinceEpoch ~/ 1000}';

/// The entries of an answer. Last.fm sends a list of one as the one itself.
Iterable<Map<String, dynamic>> _entries(Object? holder, String name) {
  if (holder is! Map) return const [];
  final value = holder[name];
  return switch (value) {
    final List<dynamic> list => list.whereType<Map<String, dynamic>>(),
    final Map<String, dynamic> one => [one],
    _ => const [],
  };
}

String _text(Object? value) => switch (value) {
  final String text => text.trim(),
  {'name': final String name} => name.trim(),
  {'#text': final String text} => text.trim(),
  {'title': final String title} => title.trim(),
  _ => '',
};

int _count(Object? value) => int.tryParse('$value') ?? 0;

/// Last.fm's gray star, which it sends for a picture it does not have.
const _noPicture = '2a96cbd8b46e442fc41c2b86b821562f';

String? _image(Object? value) {
  if (value is! List) return null;
  for (final entry in value.reversed) {
    final url = _text(entry);
    if (url.isEmpty) continue;
    if (url.contains(_noPicture)) return null;
    // The largest it lists is 300 wide; the server keeps larger ones.
    return url.replaceFirst('/300x300/', '/500x500/');
  }
  return null;
}

List<LastfmArtistRow> _artists(Object? holder) => [
  for (final entry in _entries(holder, 'artist'))
    if (_text(entry) case final name when name.isNotEmpty)
      (
        name: name,
        plays: _count(entry['playcount']),
        match: double.tryParse('${entry['match']}') ?? 0,
      ),
];

List<LastfmAlbumRow> _albums(Object? holder) => [
  for (final entry in _entries(holder, 'album'))
    // Listens without an album gather under this name.
    if (_text(entry) case final name when name.isNotEmpty && name != '(null)')
      (
        name: name,
        artist: _text(entry['artist']),
        image: _image(entry['image']),
        plays: _count(entry['playcount']),
      ),
];

List<LastfmTrackRow> _tracks(Object? holder) => [
  for (final entry in _entries(holder, 'track'))
    if (_text(entry) case final name when name.isNotEmpty)
      (
        name: name,
        artist: _text(entry['artist']),
        album: _text(entry['album']),
        image: _image(entry['image']),
        plays: _count(entry['playcount']),
      ),
];
