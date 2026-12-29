import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/scrobbling/listening_reader.dart';
import 'package:mornye/utils/request_pace.dart';

/// Reads what Last.fm tells anyone who has an API key: the listens of a
/// public profile, the charts, and what is alike. Nothing is written, so no
/// request is signed and no session goes with it.
class LastfmReader implements ListeningReader {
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
      answer.then<void>(
        (_) {},
        onError: (Object _) {
          _answers.remove(key);
        },
      ),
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

  @override
  Future<List<ListeningArtist>> topArtists(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettopartists', {
      'user': user,
      'period': _span(period),
      'limit': '$limit',
    });
    return _artists(answer['topartists']);
  }

  @override
  Future<List<ListeningAlbum>> topAlbums(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettopalbums', {
      'user': user,
      'period': _span(period),
      'limit': '$limit',
    });
    return _albums(answer['topalbums']);
  }

  @override
  Future<List<ListeningTrack>> topTracks(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async {
    final answer = await _get('user.gettoptracks', {
      'user': user,
      'period': _span(period),
      'limit': '$limit',
    });
    return _tracks(answer['toptracks']);
  }

  /// A song playing right now has no time yet and is among them.
  @override
  Future<List<ListeningTrack>> recentTracks(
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

  @override
  Future<List<ListeningArtist>> similarArtists(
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

  @override
  Future<List<ListeningAlbum>> albumsOf(String artist, {int limit = 3}) async {
    final answer = await _get('artist.gettopalbums', {
      'artist': artist,
      'autocorrect': '1',
      'limit': '$limit',
    });
    return _albums(answer['topalbums']);
  }

  @override
  Future<List<ListeningTrack>> similarTracks(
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

  @override
  Future<List<ListeningTrack>> chartTracks({int limit = 30}) async {
    final answer = await _get('chart.gettoptracks', {'limit': '$limit'});
    return _tracks(answer['tracks']);
  }

  /// Last.fm no longer says what it would recommend.
  @override
  Future<List<ListeningTrack>> suggestedTracks(String user) async => const [];

  @override
  void close() => _client.close();
}

String _span(ListeningPeriod period) => switch (period) {
  ListeningPeriod.month => '1month',
  ListeningPeriod.quarter => '3month',
  ListeningPeriod.halfYear => '6month',
  ListeningPeriod.overall => 'overall',
};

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

List<ListeningArtist> _artists(Object? holder) => [
  for (final entry in _entries(holder, 'artist'))
    if (_text(entry) case final name when name.isNotEmpty)
      (
        name: name,
        plays: _count(entry['playcount']),
        match: double.tryParse('${entry['match']}') ?? 0,
      ),
];

List<ListeningAlbum> _albums(Object? holder) => [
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

List<ListeningTrack> _tracks(Object? holder) => [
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
