import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/spotify_episodes.dart';
import 'package:mornye/services/service_library/spotify_session.dart';

part 'spotify_editor.dart';
part 'spotify_writer.dart';

/// Reads the library through an app the person made at Spotify, by the
/// public interface.
class SpotifyClient implements ServiceClient, SpotifyEpisodes {
  SpotifyClient(this._pass, {ServiceHttp? web}) : _web = web ?? ServiceHttp();

  static const _host = 'api.spotify.com';

  /// Stands for the songs marked with a heart, which are no playlist there.
  static const likedId = 'liked-songs';

  final SpotifyPass _pass;
  final ServiceHttp _web;

  Future<http.Response> _send(String method, Uri uri, {Object? body}) async {
    // The next page is a link in the answer: the token goes nowhere else.
    if (uri.host != _host || !uri.isScheme('https')) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    http.Request build(String access) {
      final request = http.Request(method, uri)
        ..headers['authorization'] = 'Bearer $access';
      if (body != null) {
        request
          ..headers['content-type'] = 'application/json'
          ..body = jsonEncode(body);
      }
      return request;
    }

    final access = await _pass.access(_web);
    final response = await _web.send(() => build(access));
    if (response.statusCode == 401) {
      final next = await _pass.access(_web, refused: access);
      return _web.send(() => build(next));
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
    throw _refusal(status);
  }

  static ServiceException _refusal(int status) =>
      ServiceException(switch (status) {
        401 => ServiceProblem.signedOut,
        403 => ServiceProblem.refused,
        _ => ServiceProblem.unexpected,
      }, status);

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.https(_host, '/v1$path', query);

  /// The pages of a list, one after the other.
  Stream<ServicePart<Map<String, dynamic>>> _pages(
    Uri first, {
    String? within,
  }) async* {
    Uri? page = first;
    while (page != null) {
      final json = await _ask('GET', page);
      final list = within == null ? json : json[within];
      if (list is! Map<String, dynamic>) break;
      yield (
        rows: serviceRows(list['items']).toList(),
        total: list['total'] is int ? list['total'] as int : null,
      );
      final next = list['next'];
      page = next is String && next.isNotEmpty ? Uri.tryParse(next) : null;
    }
  }

  /// Every row of a list that comes in pages.
  Future<List<Map<String, dynamic>>> _all(Uri first) async => [
    await for (final page in _pages(first)) ...page.rows,
  ];

  @override
  Future<String> account() async {
    final me = await _ask('GET', _uri('/me'));
    final name = me['display_name'], id = me['id'];
    if (name is String && name.trim().isNotEmpty) return name.trim();
    return id is String && id.isNotEmpty ? id : LibraryService.spotify.label;
  }

  @override
  Future<List<ServicePlaylist>> playlists() async {
    final liked = await _liked();
    final user = await _user();
    return [
      ?liked,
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
            editable:
                row['collaborative'] == true ||
                switch (row['owner']) {
                  {'id': final String id} => id == user,
                  _ => false,
                },
          ),
    ];
  }

  /// What Spotify calls the person; null when it does not tell.
  Future<String?> _user() async {
    try {
      final id = (await _ask('GET', _uri('/me')))['id'];
      return id is String ? id : null;
    } on ServiceException catch (error) {
      if (!error.problem.passing) rethrow;
      return null;
    }
  }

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
  int get sideBySide => 1;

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
  Stream<ServicePart<ServiceAlbum>> albums() async* {
    await for (final page in _pages(_uri('/me/albums', {'limit': '50'}))) {
      yield (
        rows: [
          for (final row in page.rows)
            if (row['album'] case {'id': final String id} && final album)
              ServiceAlbum(
                id: 'spotify:album:$id',
                name: _text(album['name']),
                artist: _names(album['artists']),
                cover: _picture(album['images']),
                year: _year(album['release_date']),
                added: serviceDate(row['added_at']),
                tracks: await _albumSongs(Map<String, dynamic>.from(album)),
              ),
        ],
        total: page.total,
      );
    }
  }

  /// The songs that came along with [album], and those that did not.
  Future<List<Track>> _albumSongs(Map<String, dynamic> album) async {
    final list = album['tracks'] ?? album['items'];
    if (list is! Map<String, dynamic>) return const [];
    final next = list['next'];
    final more = next is String ? Uri.tryParse(next) : null;
    return [
      for (final song in serviceRows(list['items'])) ?_track(song, album),
      if (more != null)
        for (final song in await _all(more)) ?_track(song, album),
    ];
  }

  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async =>
      albums;

  @override
  Stream<ServicePart<ServiceArtist>> artists() =>
      _pages(
        _uri('/me/following', {'type': 'artist', 'limit': '50'}),
        within: 'artists',
      ).map(
        (page) => (
          rows: [
            for (final row in page.rows)
              if (row['id'] case final String id)
                ServiceArtist(
                  id: 'spotify:artist:$id',
                  name: _text(row['name']),
                  picture: _picture(row['images']),
                ),
          ],
          total: page.total,
        ),
      );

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
    if (plainTitle(track.name).isEmpty) return null;
    final found = await _search('${track.name} ${track.artistName}');
    return closestSong(track, [
      for (final song in found)
        (
          id: song['uri'] as String,
          name: _text(song['name']),
          artists: [
            for (final artist in serviceRows(song['artists']))
              _text(artist['name']),
          ],
          seconds: switch (song['duration_ms']) {
            final num millis => (millis / 1000).round(),
            _ => 0,
          },
        ),
    ]);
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
  Future<String?> findEpisode({
    required String title,
    required String show,
    required Duration length,
  }) async => spotifyEpisodeIn(
    await _ask('GET', spotifyEpisodeSearch(title, show)),
    title: title,
    length: length,
  );

  @override
  Future<void> createPlaylist(String name, List<String> songs) async {
    await writer.addSongs(await writer.makePlaylist(name), songs);
  }

  @override
  late final ServiceWriter writer = _SpotifyWriter(this);

  @override
  ServiceEditor get editor => _SpotifyEditor(this);

  /// Only Spotify's own apps get those.
  @override
  ServiceFeeds? get feeds => null;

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
