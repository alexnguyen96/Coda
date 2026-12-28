import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/service_client.dart';

/// A sign-in at Spotify through the person's own app there.
class SpotifySession {
  const SpotifySession({
    required this.clientId,
    required this.access,
    required this.refresh,
    required this.expires,
  });

  static SpotifySession? fromJson(Map<String, dynamic> json) {
    final clientId = json['clientId'], access = json['access'];
    final refresh = json['refresh'];
    final expires = DateTime.tryParse('${json['expires']}');
    if (clientId is! String ||
        access is! String ||
        refresh is! String ||
        expires == null) {
      return null;
    }
    return SpotifySession(
      clientId: clientId,
      access: access,
      refresh: refresh,
      expires: expires,
    );
  }

  final String clientId;
  final String access;
  final String refresh;
  final DateTime expires;

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'access': access,
    'refresh': refresh,
    'expires': expires.toIso8601String(),
  };
}

/// Trades a sign-in code or a refresh token for a session.
Future<SpotifySession> requestSpotifySession(
  ServiceHttp web, {
  required String clientId,
  required Map<String, String> grant,
  String refresh = '',
}) async {
  final response = await web.send(
    () =>
        http.Request('POST', Uri.https('accounts.spotify.com', '/api/token'))
          ..bodyFields = {...grant, 'client_id': clientId},
  );
  // Both a code that is used up and a sign-in taken back answer 400.
  if (response.statusCode == 400 || response.statusCode == 401) {
    throw ServiceException(ServiceProblem.signedOut, response.statusCode);
  }
  if (response.statusCode != 200) {
    throw ServiceException(ServiceProblem.unexpected, response.statusCode);
  }
  final json = ServiceHttp.json(response);
  final access = json['access_token'], next = json['refresh_token'];
  final seconds = json['expires_in'];
  if (access is! String || access.isEmpty) {
    throw const ServiceException(ServiceProblem.unexpected);
  }
  return SpotifySession(
    clientId: clientId,
    access: access,
    // Spotify hands out a new refresh token only some of the time.
    refresh: next is String && next.isNotEmpty ? next : refresh,
    expires: DateTime.now().add(
      Duration(seconds: seconds is num ? seconds.toInt() : 3600),
    ),
  );
}

class SpotifyClient implements ServiceClient {
  SpotifyClient({
    required SpotifySession session,
    required this.onSession,
    ServiceHttp? web,
  }) : _session = session,
       _web = web ?? ServiceHttp();

  static const _host = 'api.spotify.com';

  /// Stands for the songs marked with a heart, which are no playlist there.
  static const likedId = 'liked-songs';

  final ServiceHttp _web;
  SpotifySession _session;

  /// Keeps a renewed session.
  final Future<void> Function(SpotifySession session) onSession;
  Future<void>? _renewing;

  Future<void> _renew() => _renewing ??= () async {
    try {
      _session = await requestSpotifySession(
        _web,
        clientId: _session.clientId,
        grant: {
          'grant_type': 'refresh_token',
          'refresh_token': _session.refresh,
        },
        refresh: _session.refresh,
      );
      await onSession(_session);
    } finally {
      _renewing = null;
    }
  }();

  Future<http.Response> _send(String method, Uri uri, {Object? body}) async {
    // The next page is a link in the answer: the token goes nowhere else.
    if (uri.host != _host || !uri.isScheme('https')) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    if (_session.expires.isBefore(
      DateTime.now().add(const Duration(minutes: 1)),
    )) {
      await _renew();
    }
    http.Request build() {
      final request = http.Request(method, uri)
        ..headers['authorization'] = 'Bearer ${_session.access}';
      if (body != null) {
        request
          ..headers['content-type'] = 'application/json'
          ..body = jsonEncode(body);
      }
      return request;
    }

    var response = await _web.send(build);
    if (response.statusCode == 401) {
      await _renew();
      response = await _web.send(build);
    }
    return response;
  }

  Future<Map<String, dynamic>> _ask(
    String method,
    Uri uri, {
    Object? body,
  }) async {
    final response = await _send(method, uri, body: body);
    final status = response.statusCode;
    if (status >= 200 && status < 300) return ServiceHttp.json(response);
    throw ServiceException(switch (status) {
      401 => ServiceProblem.signedOut,
      403 => ServiceProblem.refused,
      _ => ServiceProblem.unexpected,
    }, status);
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.https(_host, '/v1$path', query);

  /// Every row of a list that comes in pages.
  Future<List<Map<String, dynamic>>> _all(Uri first, {String? within}) async {
    final rows = <Map<String, dynamic>>[];
    Uri? page = first;
    while (page != null) {
      final json = await _ask('GET', page);
      final list = within == null ? json : json[within];
      if (list is! Map<String, dynamic>) break;
      rows.addAll(serviceRows(list['items']));
      final next = list['next'];
      page = next is String && next.isNotEmpty ? Uri.tryParse(next) : null;
    }
    return rows;
  }

  @override
  Future<String> account() async {
    final me = await _ask('GET', _uri('/me'));
    final name = me['display_name'], id = me['id'];
    if (name is String && name.trim().isNotEmpty) return name.trim();
    return id is String && id.isNotEmpty ? id : LibraryService.spotify.label;
  }

  @override
  Future<List<ServicePlaylist>> playlists() async => [
    ?await _liked(),
    for (final row in await _all(_uri('/me/playlists', {'limit': '50'})))
      if (row['id'] case final String id)
        ServicePlaylist(
          id: id,
          name: _text(row['name']),
          owner: switch (row['owner']) {
            {'display_name': final String name} => name,
            {'id': final String name} => name,
            _ => '',
          },
          cover: _picture(row['images']),
          // Spotify calls the songs "items" since 2026, "tracks" before.
          count: switch (row['items'] ?? row['tracks']) {
            {'total': final int total} => total,
            _ => 0,
          },
          revision: row['snapshot_id'] as String?,
        ),
  ];

  Future<ServicePlaylist?> _liked() async {
    final list = await _ask('GET', _uri('/me/tracks', {'limit': '1'}));
    final total = list['total'];
    if (total is! int || total == 0) return null;
    final newest = serviceRows(list['items']).firstOrNull?['added_at'];
    return ServicePlaylist(
      id: likedId,
      name: 'Liked Songs',
      count: total,
      revision: '$total:$newest',
    );
  }

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    if (playlist.id == likedId) {
      final rows = await _all(_uri('/me/tracks', {'limit': '50'}));
      return [for (final row in rows) ?_entry(row)];
    }
    try {
      final rows = await _all(
        _uri('/playlists/${Uri.encodeComponent(playlist.id)}/items', {
          'limit': '100',
          'additional_types': 'track',
        }),
      );
      return [for (final row in rows) ?_entry(row)];
    } on ServiceException catch (error) {
      // Of other people's playlists Spotify may only tell the name.
      if (error.status == 403 || error.status == 404) return null;
      rethrow;
    }
  }

  static Track? _entry(Map<String, dynamic> row) {
    final song = row['item'] ?? row['track'];
    if (song is! Map<String, dynamic> || song['type'] == 'episode') return null;
    final album = song['album'];
    return _track(song, album is Map<String, dynamic> ? album : const {});
  }

  @override
  Future<List<ServiceAlbum>> albums() async {
    final albums = <ServiceAlbum>[];
    for (final row in await _all(_uri('/me/albums', {'limit': '50'}))) {
      final album = row['album'];
      if (album is! Map<String, dynamic>) continue;
      final id = album['id'];
      if (id is! String) continue;
      final list = album['tracks'] ?? album['items'];
      final songs = <Map<String, dynamic>>[];
      if (list is Map<String, dynamic>) {
        songs.addAll(serviceRows(list['items']));
        final next = list['next'];
        final more = next is String ? Uri.tryParse(next) : null;
        if (more != null) songs.addAll(await _all(more));
      }
      albums.add(
        ServiceAlbum(
          id: 'spotify:album:$id',
          name: _text(album['name']),
          artist: _names(album['artists']),
          cover: _picture(album['images']),
          year: _year(album['release_date']),
          tracks: [for (final song in songs) ?_track(song, album)],
        ),
      );
    }
    return albums;
  }

  @override
  Future<List<ServiceArtist>> artists() async => [
    for (final row in await _all(
      _uri('/me/following', {'type': 'artist', 'limit': '50'}),
      within: 'artists',
    ))
      if (row['id'] case final String id)
        ServiceArtist(
          id: 'spotify:artist:$id',
          name: _text(row['name']),
          picture: _picture(row['images']),
        ),
  ];

  @override
  Future<List<String?>> find(List<Track> tracks) async => [
    for (final track in tracks) await _find(track),
  ];

  Future<String?> _find(Track track) async {
    if (track.id.startsWith('spotify:track:')) return track.id;
    final isrc = track.isrc?.trim().toUpperCase() ?? '';
    if (RegExp(r'^[A-Z0-9]{12}$').hasMatch(isrc)) {
      final found = await _search('isrc:$isrc');
      if (found.firstOrNull case final song?) return song['uri'] as String?;
    }
    final title = plainTitle(track.name);
    if (title.isEmpty) return null;
    final found = await _search('${track.name} ${track.artistName}');
    for (final song in found) {
      if (plainTitle(_text(song['name'])) != title) continue;
      final artists = [
        for (final artist in serviceRows(song['artists']))
          plainTitle(_text(artist['name'])),
      ];
      final wanted = plainTitle(track.artistName);
      if (artists.any((name) => name.isNotEmpty && wanted.contains(name))) {
        return song['uri'] as String?;
      }
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> _search(String query) async {
    final answer = await _ask(
      'GET',
      _uri('/search', {'q': query, 'type': 'track', 'limit': '5'}),
    );
    return [
      for (final song in serviceRows(switch (answer['tracks']) {
        {'items': final List<dynamic> items} => items,
        _ => null,
      }))
        if (song['uri'] is String) song,
    ];
  }

  @override
  Future<void> createPlaylist(String name, List<String> songs) async {
    final made = await _ask(
      'POST',
      _uri('/me/playlists'),
      body: {'name': name, 'public': false},
    );
    final id = made['id'];
    if (id is! String) throw const ServiceException(ServiceProblem.unexpected);
    for (var start = 0; start < songs.length; start += 100) {
      await _ask(
        'POST',
        _uri('/playlists/${Uri.encodeComponent(id)}/items'),
        body: {'uris': songs.skip(start).take(100).toList()},
      );
    }
  }

  @override
  void close() => _web.close();
}

String _text(Object? value) => value is String ? value.trim() : '';

String _names(Object? artists) => [
  for (final artist in serviceRows(artists)) _text(artist['name']),
].where((name) => name.isNotEmpty).join(', ');

String _year(Object? date) {
  final text = _text(date);
  return text.length >= 4 ? text.substring(0, 4) : '';
}

/// The largest picture, which Spotify lists first; some come without sizes.
String? _picture(Object? images) {
  Map<String, dynamic>? best;
  for (final image in serviceRows(images)) {
    if (image['url'] is! String) continue;
    final width = image['width'] as num? ?? 0;
    if (best == null || width > (best['width'] as num? ?? 0)) best = image;
  }
  return best?['url'] as String?;
}

Track? _track(Map<String, dynamic> song, Map<String, dynamic> album) {
  final name = _text(song['name']);
  if (name.isEmpty) return null;
  final id = song['id'];
  final millis = song['duration_ms'];
  final links = song['external_urls'];
  final codes = song['external_ids'];
  return Track(
    // A file the person added to Spotify has an address but no id.
    id: id is String ? 'spotify:track:$id' : _text(song['uri']),
    name: name,
    artistName: _names(song['artists']),
    albumName: _text(album['name']),
    albumArtist: _names(album['artists']),
    coverUrl: _picture(album['images']),
    isrc: codes is Map ? codes['isrc'] as String? : null,
    externalUrl: links is Map ? trackPageUrl(links['spotify']) : null,
    duration: millis is num ? (millis / 1000).round() : 0,
    trackNumber: song['track_number'] as int?,
    discNumber: song['disc_number'] as int?,
    releaseDate: album['release_date'] as String?,
    albumType: album['album_type'] as String?,
    totalTracks: album['total_tracks'] as int?,
    explicit: song['explicit'] as bool?,
  );
}
