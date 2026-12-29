import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/constants/app_info.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_api.dart';
import 'package:mornye/services/music_catalog.dart';
import 'package:mornye/services/scrobbling/listening_reader.dart';
import 'package:mornye/utils/request_pace.dart';

/// Reads the public side of ListenBrainz: the listens and statistics of a
/// profile, its recommendations, and what is alike. All of it is open to
/// anyone, so the user token never goes with a request.
class ListenBrainzReader implements ListeningReader {
  ListenBrainzReader({
    this.server = listenBrainzDefaultServer,
    http.Client? client,
    RequestPace? pace,
    DateTime Function()? now,
  }) : _client = client ?? http.Client(),
       _pace = pace ?? RequestPace(const Duration(seconds: 1)),
       _now = now ?? DateTime.now;

  /// The API root, without the `/1/` version segment.
  final String server;
  final http.Client _client;

  /// ListenBrainz asks each app for no more than one request a second.
  final RequestPace _pace;
  final DateTime Function() _now;

  /// Where ListenBrainz answers what sounds alike. A server of one's own has
  /// no such place, and what is played there is not told to this one.
  static const _alike = 'https://labs.api.listenbrainz.org';
  static const _alikeArtists =
      'session_based_days_7500_session_300_contribution_5_threshold_10_'
      'limit_100_filter_True_skip_30';
  static const _alikeSongs =
      'session_based_days_7500_session_300_contribution_5_threshold_15_'
      'limit_50_skip_30';

  /// How many of its recommendations are looked at, and how many are named.
  static const _suggested = 200;
  static const _named = 40;

  static const _headers = {
    'User-Agent': '${AppInfo.appName}/${AppInfo.version}',
    'Accept': 'application/json',
  };

  /// Several shelves start from the same list, which is asked for once.
  final _answers = <Uri, Future<Object?>>{};

  /// The numbers of the artists and songs named so far: what is alike is
  /// asked for by number.
  final _artistIds = <String, String>{};
  final _songIds = <String, String>{};

  Future<Object?> _get(String path, Map<String, String> query, {String? host}) {
    final uri = Uri.parse(
      '${host ?? '$server/1'}/$path',
    ).replace(queryParameters: query);
    final known = _answers[uri];
    if (known != null) return known;
    final answer = _pace.run(() => _ask(uri));
    _answers[uri] = answer;
    // A failure is not worth keeping: the next shelf tries again.
    unawaited(
      answer.then<void>(
        (_) {},
        onError: (Object _) {
          _answers.remove(uri);
        },
      ),
    );
    return answer;
  }

  /// Null where nothing has been counted yet, as for a new listener.
  Future<Object?> _ask(Uri uri) async {
    final response = await _client
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 25));
    if (response.statusCode == 204) return null;
    if (response.statusCode != 200) {
      throw ListenBrainzException(response.statusCode);
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<List<Map<String, dynamic>>> _statistics(
    String of,
    String entity,
    String range,
    int limit,
  ) async {
    final answer = await _get('stats/$of/${entity.replaceAll('_', '-')}', {
      'range': range,
      'count': '$limit',
    });
    return _entries(_at(answer, 'payload'), entity);
  }

  static String _user(String user) => 'user/${Uri.encodeComponent(user)}';

  /// The month that runs, or in its first days the one before.
  String _range(ListeningPeriod period) => switch (period) {
    ListeningPeriod.month => _now().toUtc().day > 7 ? 'this_month' : 'month',
    ListeningPeriod.quarter => 'quarter',
    ListeningPeriod.halfYear => 'half_yearly',
    ListeningPeriod.overall => 'all_time',
  };

  @override
  Future<List<ListeningArtist>> topArtists(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async {
    final rows = await _statistics(
      _user(user),
      'artists',
      _range(period),
      limit,
    );
    return [
      for (final row in rows)
        if (_text(row['artist_name']) case final name when name.isNotEmpty)
          () {
            _remember(_artistIds, catalogName(name), row['artist_mbid']);
            return (name: name, plays: _count(row['listen_count']), match: 0.0);
          }(),
    ];
  }

  @override
  Future<List<ListeningAlbum>> topAlbums(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async => [
    for (final row in await _statistics(
      _user(user),
      'release_groups',
      _range(period),
      limit,
    ))
      if (_text(row['release_group_name']) case final name when name.isNotEmpty)
        (
          name: name,
          artist: _artist(row, row),
          image: _cover(row),
          plays: _count(row['listen_count']),
        ),
  ];

  @override
  Future<List<ListeningTrack>> topTracks(
    String user, {
    required ListeningPeriod period,
    int limit = 50,
  }) async => _songs(
    await _statistics(_user(user), 'recordings', _range(period), limit),
  );

  @override
  Future<List<ListeningTrack>> chartTracks({int limit = 30}) async {
    // Two editions of a song count as two there.
    final rows = _songs(
      await _statistics('sitewide', 'recordings', 'week', limit * 2),
    );
    final seen = <String>{};
    return [
      for (final row in rows)
        if (seen.add(_song(row.name, row.artist))) row,
    ].take(limit).toList();
  }

  @override
  Future<List<ListeningTrack>> recentTracks(
    String user, {
    DateTime? from,
    DateTime? to,
    int limit = 200,
  }) async {
    final answer = await _get('${_user(user)}/listens', {
      'count': '$limit',
      'min_ts': ?_seconds(from),
      'max_ts': ?_seconds(to),
    });
    return _listens(_entries(_at(answer, 'payload'), 'listens'));
  }

  /// Its recommendations are made anew about once a week and there are many,
  /// so every day shows others. Those never heard come first.
  @override
  Future<List<ListeningTrack>> suggestedTracks(String user) async {
    final Object? answer;
    try {
      answer = await _get('cf/recommendation/${_user(user)}/recording', {
        'count': '$_suggested',
      });
    } on ListenBrainzException catch (error) {
      // There are none for who has listened little.
      if (error.statusCode == 404) return const [];
      rethrow;
    }
    final fresh = <String>[];
    final heard = <String>[];
    for (final row in _entries(_at(answer, 'payload'), 'mbids')) {
      final id = _text(row['recording_mbid']);
      if (id.isEmpty) continue;
      (row['latest_listened_at'] == null ? fresh : heard).add(id);
    }
    final day = _now().difference(DateTime(2020)).inDays;
    final ids = [
      ..._turned(fresh, day * _named ~/ 2),
      ..._turned(heard, day * _named ~/ 2),
    ].take(_named).toList();
    if (ids.isEmpty) return const [];
    final details = await _get('metadata/recording/', {
      'recording_mbids': ids.join(','),
      'inc': 'artist release',
    });
    return [
      for (final id in ids)
        if (_at(details, id) case final Map<dynamic, dynamic> found)
          if (_text(_at(found['recording'], 'name')) case final name
              when name.isNotEmpty)
            (
              name: name,
              artist: _artist(found['artist'], {
                'artist_name': _at(found['artist'], 'name'),
              }),
              album: _text(_at(found['release'], 'name')),
              image: _cover(found['release']),
              plays: 0,
            ),
    ];
  }

  @override
  Future<List<ListeningArtist>> similarArtists(
    String artist, {
    int limit = 20,
  }) async {
    final id = _artistIds[catalogName(artist)];
    if (id == null || server != listenBrainzDefaultServer) return const [];
    final rows = _list(
      await _get('similar-artists/json', {
        'artist_mbids': id,
        'algorithm': _alikeArtists,
      }, host: _alike),
    );
    final most = _score(rows.firstOrNull);
    return [
      for (final row in rows.take(limit))
        if (_text(row['name']) case final name when name.isNotEmpty)
          (name: name, plays: 0, match: most == 0 ? 0.0 : _score(row) / most),
    ];
  }

  /// ListenBrainz tells the best known albums only to who signs in, so they
  /// are left to the catalog.
  @override
  Future<List<ListeningAlbum>> albumsOf(String artist, {int limit = 3}) async =>
      const [];

  @override
  Future<List<ListeningTrack>> similarTracks(
    String track,
    String artist, {
    int limit = 12,
  }) async {
    final id = _songIds[_song(track, artist)];
    if (id == null || server != listenBrainzDefaultServer) return const [];
    final rows = _list(
      await _get('similar-recordings/json', {
        'recording_mbids': id,
        'algorithm': _alikeSongs,
      }, host: _alike),
    );
    return [
      for (final row in rows.take(limit))
        if (_text(row['recording_name']) case final name when name.isNotEmpty)
          (
            name: name,
            artist: _text(row['artist_credit_name']),
            album: _text(row['release_name']),
            image: _cover(row),
            plays: 0,
          ),
    ];
  }

  List<ListeningTrack> _songs(List<Map<String, dynamic>> rows) => [
    for (final row in rows)
      if (_text(row['track_name']) case final name when name.isNotEmpty)
        _heard(
          name,
          _artist(row, row),
          row['recording_mbid'],
          album: _text(row['release_name']),
          image: _cover(row),
          plays: _count(row['listen_count']),
        ),
  ];

  /// Listens, with what ListenBrainz matched them to.
  List<ListeningTrack> _listens(List<Map<String, dynamic>> rows) => [
    for (final row in rows)
      if (row['track_metadata'] case final Map<dynamic, dynamic> song)
        if (_text(song['track_name']) case final name when name.isNotEmpty)
          _heard(
            name,
            _artist(song['mbid_mapping'], song),
            _at(song['mbid_mapping'], 'recording_mbid'),
            album: _text(song['release_name']),
            image: _cover(song['mbid_mapping']),
          ),
  ];

  ListeningTrack _heard(
    String name,
    String artist,
    Object? id, {
    required String album,
    required String? image,
    int plays = 0,
  }) {
    _remember(_songIds, _song(name, artist), id);
    return (
      name: name,
      artist: artist,
      album: album,
      image: image,
      plays: plays,
    );
  }

  static void _remember(Map<String, String> ids, String key, Object? id) {
    final text = _text(id);
    if (text.isNotEmpty) ids.putIfAbsent(key, () => text);
  }

  @override
  void close() => _client.close();
}

String _song(String name, String artist) =>
    '${catalogName(name)}\n${catalogName(artist)}';

/// [ids] from another place on, by [steps].
List<String> _turned(List<String> ids, int steps) {
  if (ids.isEmpty) return ids;
  final start = steps % ids.length;
  return [...ids.skip(start), ...ids.take(start)];
}

String? _seconds(DateTime? time) =>
    time == null ? null : '${time.toUtc().millisecondsSinceEpoch ~/ 1000}';

Object? _at(Object? holder, String key) => holder is Map ? holder[key] : null;

List<Map<String, dynamic>> _list(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>().toList() : const [];

List<Map<String, dynamic>> _entries(Object? holder, String key) =>
    _list(_at(holder, key));

String _text(Object? value) => value is String ? value.trim() : '';

int _count(Object? value) => value is num ? value.toInt() : 0;

double _score(Map<String, dynamic>? row) =>
    row?['score'] is num ? (row!['score'] as num).toDouble() : 0;

/// Who a song or an album is by. Of several, the one named first: catalogs
/// and artist pages go by one name. [row] has them written out as one.
String _artist(Object? credits, Map<dynamic, dynamic> row) {
  final first = _entries(credits, 'artists').firstOrNull;
  final name = _text(first?['artist_credit_name'] ?? first?['name']);
  return name.isEmpty ? _text(row['artist_name']) : name;
}

/// The cover in the open archive ListenBrainz takes its own from.
String? _cover(Object? row) {
  final release = _text(_at(row, 'caa_release_mbid'));
  final picture = _at(row, 'caa_id');
  return release.isEmpty || picture is! int
      ? null
      : 'https://coverartarchive.org/release/$release/$picture-500.jpg';
}
