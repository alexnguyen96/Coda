import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:mornye/models/service_feed.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/services/service_library/service_writer.dart';

part 'apple_music_editor.dart';
part 'apple_music_feeds.dart';
part 'apple_music_writer.dart';

/// A sign-in at Apple Music: the token its web player keeps for the person,
/// and the one that player shows for itself.
class AppleMusicSession {
  const AppleMusicSession({required this.user, this.app});

  static AppleMusicSession? fromJson(Map<String, dynamic> json) {
    final user = json['user'];
    if (user is! String || user.isEmpty) return null;
    return AppleMusicSession(user: user, app: json['app'] as String?);
  }

  /// The `media-user-token` cookie of music.apple.com.
  final String user;

  /// The web player's own token, the same for everyone.
  final String? app;

  Map<String, Object?> toJson() => {'user': user, 'app': ?app};
}

/// The media user token in what a person pasted: the value by itself, or the
/// cookie or a whole line of cookies around it. Null when there is none.
String? readMediaUserToken(String pasted) {
  var text = pasted.trim();
  final named = RegExp(
    r'''media-user-token["']?\s*[=:\t ]\s*["']?([^;"'\s]+)''',
    caseSensitive: false,
  ).firstMatch(text);
  if (named != null) text = named.group(1)!;
  text = text.replaceAll(RegExp(r'''^["']+|["';]+$'''), '');
  if (text.contains('%')) {
    try {
      text = Uri.decodeComponent(text);
    } on ArgumentError {
      return null;
    }
  }
  // What it says is Apple's own matter; only its letters can be checked.
  return RegExp(r'^[A-Za-z0-9+/=_.\-]{40,}$').hasMatch(text) ? text : null;
}

/// When [token], a JSON Web Token of the web player, runs out. Null for any
/// other token.
DateTime? webPlayerTokenEnd(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    if (payload is! Map || payload['iss'] != 'AMPWebPlay') return null;
    final end = payload['exp'];
    return end is int
        ? DateTime.fromMillisecondsSinceEpoch(end * 1000, isUtc: true)
        : null;
  } on FormatException {
    return null;
  }
}

class AppleMusicClient implements ServiceClient {
  AppleMusicClient({
    required AppleMusicSession session,
    required this.onSession,
    ServiceHttp? web,
    DateTime Function()? now,
  }) : _session = session,
       _web = web ?? ServiceHttp(),
       _now = now ?? DateTime.now;

  static const _host = 'amp-api.music.apple.com';
  static const _site = 'music.apple.com';

  final ServiceHttp _web;
  final DateTime Function() _now;
  AppleMusicSession _session;

  /// Keeps the session with a new token of the web player.
  final Future<void> Function(AppleMusicSession session) onSession;

  Future<String>? _appToken;
  Future<String>? _country;

  /// The recording codes already looked up, by catalog id.
  final _codes = <String, String>{};

  /// The web player's token, read again from its page once it has run out or
  /// was turned down.
  Future<String> _app({bool fresh = false}) {
    if (fresh) _appToken = null;
    return _appToken ??= () async {
      final kept = _session.app;
      final end = kept == null ? null : webPlayerTokenEnd(kept);
      if (!fresh &&
          kept != null &&
          end != null &&
          end.isAfter(_now().add(const Duration(hours: 1)))) {
        return kept;
      }
      try {
        final token = await _readApp();
        _session = AppleMusicSession(user: _session.user, app: token);
        await onSession(_session);
        return token;
      } on Object {
        _appToken = null;
        rethrow;
      }
    }();
  }

  Future<String> _readApp() async {
    Future<String> read(String path) async {
      // Only the page and its script: neither is told who asks.
      final response = await _web.send(
        () => http.Request('GET', Uri.https(_site, path)),
      );
      if (response.statusCode != 200) {
        throw ServiceException(ServiceProblem.unexpected, response.statusCode);
      }
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    }

    final page = await read('/us/search');
    final scripts = {
      for (final script in RegExp(
        r'/assets/index[A-Za-z0-9~_.\-]*\.js',
      ).allMatches(page))
        script.group(0)!,
    };
    final tokens = RegExp(
      r'eyJ[A-Za-z0-9_\-]+\.eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+',
    );
    for (final script in scripts.take(4)) {
      for (final match in tokens.allMatches(await read(script))) {
        final end = webPlayerTokenEnd(match.group(0)!);
        if (end != null && end.isAfter(_now())) return match.group(0)!;
      }
    }
    throw const ServiceException(ServiceProblem.unexpected);
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    Object? body,
    int attempts = 4,
  }) async {
    // The next page is a link in the answer: the tokens go nowhere else.
    if (uri.host != _host || !uri.isScheme('https')) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    Future<http.Response> ask(String app) => _web.send(() {
      final request = http.Request(method, uri)
        ..headers.addAll({
          'authorization': 'Bearer $app',
          'media-user-token': _session.user,
          'origin': 'https://$_site',
        });
      if (body != null) {
        request
          ..headers['content-type'] = 'application/json'
          ..body = jsonEncode(body);
      }
      return request;
    }, attempts: attempts);

    final response = await ask(await _app());
    // 401 is about the web player's token, 403 about the person's.
    if (response.statusCode != 401) return response;
    return ask(await _app(fresh: true));
  }

  /// The answer, or null for 404, which is how Apple says that a list is
  /// empty.
  Future<Map<String, dynamic>?> _ask(
    String method,
    Uri uri, {
    Object? body,
    int attempts = 4,
  }) async {
    final response = await _send(method, uri, body: body, attempts: attempts);
    final status = response.statusCode;
    if (status == 404) return null;
    if (status >= 200 && status < 300) {
      return response.bodyBytes.isEmpty ? const {} : ServiceHttp.json(response);
    }
    throw ServiceException(switch (status) {
      403 => ServiceProblem.signedOut,
      _ => ServiceProblem.unexpected,
    }, status);
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.https(_host, '/v1$path', query);

  /// How many rows to ask for when the server fails at more of them.
  static const _smallerPages = [25, 5];

  /// The pages of a list, one after the other; none when there is no such
  /// list. The link to the next page leaves out what was asked of the first.
  Stream<ServicePart<Map<String, dynamic>>> _pages(Uri first) async* {
    final asked = {...first.queryParameters};
    // A list that leads back to itself would never end.
    final seen = <String>{};
    Uri? page = first;
    while (page != null) {
      final size = int.tryParse(asked['limit'] ?? '') ?? 0;
      final smaller = _smallerPages.where((other) => other < size).firstOrNull;
      final Map<String, dynamic>? json;
      try {
        json = await _ask('GET', page, attempts: smaller == null ? 3 : 2);
      } on ServiceException catch (error) {
        final large =
            error.problem == ServiceProblem.slow || (error.status ?? 0) >= 500;
        if (smaller == null || !large) rethrow;
        asked['limit'] = '$smaller';
        page = page.replace(
          queryParameters: {...page.queryParameters, 'limit': '$smaller'},
        );
        continue;
      }
      if (json == null) return;
      yield (
        rows: serviceRows(json['data']).toList(),
        total: switch (json['meta']) {
          {'total': final int total} => total,
          _ => null,
        },
      );
      final next = json['next'];
      if (next is! String || next.isEmpty || !seen.add(next)) return;
      final link = first.resolve(next);
      page = link.replace(queryParameters: {...asked, ...link.queryParameters});
    }
  }

  /// Every row of a list that comes in pages.
  Future<List<Map<String, dynamic>>> _all(Uri first) async => [
    await for (final page in _pages(first)) ...page.rows,
  ];

  Future<String> _storefront() => _country ??= () async {
    try {
      final answer = await _ask('GET', _uri('/me/storefront'));
      final id = serviceRows(answer?['data']).firstOrNull?['id'];
      if (id is! String || !RegExp(r'^[a-z]{2}$').hasMatch(id)) {
        throw const ServiceException(ServiceProblem.unexpected);
      }
      return id;
    } on Object {
      _country = null;
      rethrow;
    }
  }();

  @override
  Future<String> account() async {
    // Fails when the token is not good, which is what matters here.
    await _storefront();
    try {
      final answer = await _ask('GET', _uri('/me/social-profile'));
      final profile = serviceRows(answer?['data']).firstOrNull;
      final name = _text(_attributes(profile)['name']);
      if (name.isNotEmpty) return name;
    } on ServiceException {
      // Only people who share what they hear have a name there.
    }
    return LibraryService.appleMusic.label;
  }

  @override
  Future<List<ServicePlaylist>> playlists() async => [
    for (final row in await _all(
      _uri('/me/library/playlists', {'limit': '100', 'extend': 'tags'}),
    ))
      if (row['id'] case final String id
          when !_isFavouriteSongs(_attributes(row)))
        ServicePlaylist(
          id: id,
          name: _text(_attributes(row)['name']),
          owner: _text(_attributes(row)['curatorName']),
          cover: _picture(_attributes(row)['artwork']),
          added: serviceDate(_attributes(row)['dateAdded']),
          revision: _revision(_attributes(row)),
          editable: _attributes(row)['canEdit'] == true,
        ),
  ];

  /// Whether this is the list Apple keeps by itself of the songs marked as
  /// favourites, which Coda leaves out. Its name is another one in every
  /// language, and a playlist of the person's own may have the same.
  static bool _isFavouriteSongs(Map<String, dynamic> about) =>
      about['canDelete'] == false &&
      switch (about['tags']) {
        final List<dynamic> tags => tags.contains('favorited'),
        _ => false,
      };

  /// The day a playlist of the person's own changed last. For those of others
  /// Apple often leaves it behind, so they have none. As it does not say what
  /// counts as a change, each is read anew every week.
  String? _revision(Map<String, dynamic> about) {
    final changed = _text(about['lastModifiedDate']);
    if (changed.isEmpty || about['canEdit'] != true) return null;
    final week = _now().millisecondsSinceEpoch ~/ _week.inMilliseconds;
    return '$changed/$week';
  }

  static const _week = Duration(days: 7);

  @override
  int get sideBySide => 4;

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    final path = await _place('playlists', playlist.id);
    List<Map<String, dynamic>>? rows;
    try {
      rows = await _all(_uri('$path/tracks', {'limit': '100'}));
    } on ServiceException catch (error) {
      if (!error.problem.passing) rethrow;
      rows = await _songsAlong(path);
      if (rows == null) rethrow;
    }
    await _readCodes(rows);
    return _tracks(rows);
  }

  /// The songs of the playlist at [path] as they come along with itself, for
  /// when Apple fails at the list of them. Null unless all are there, as a
  /// part would look like songs taken out.
  Future<List<Map<String, dynamic>>?> _songsAlong(String path) async {
    try {
      final answer = await _ask(
        'GET',
        _uri(path, {'include': 'tracks'}),
        attempts: 2,
      );
      final row = serviceRows(answer?['data']).firstOrNull;
      final list = row == null ? null : _relation(row, 'tracks');
      if (list == null) return null;
      final songs = await _related(row!, 'tracks');
      final total = switch (list['meta']) {
        {'total': final int total} => total,
        _ => 0,
      };
      return songs.length < total ? null : songs;
    } on ServiceException catch (error) {
      if (!error.problem.passing) rethrow;
      return null;
    }
  }

  static final _inShop = RegExp(r'^(?:\d+|pl\..+)$');

  /// Where the album or playlist [id] is: in the person's library, or in the
  /// shop, whose ids look different.
  Future<String> _place(String kind, String id) async => _inShop.hasMatch(id)
      ? '/catalog/${await _storefront()}/$kind/${Uri.encodeComponent(id)}'
      : '/me/library/$kind/${Uri.encodeComponent(id)}';

  static final _albumPrefix = '${LibraryService.appleMusic.scheme}:album:';

  @override
  Stream<ServicePart<ServiceAlbum>> albums() =>
      _pages(_uri('/me/library/albums', {'limit': '100'})).map(
        (page) => (
          rows: [
            for (final row in page.rows)
              if (row['id'] case final String id)
                ServiceAlbum(
                  id: '$_albumPrefix$id',
                  name: _text(_attributes(row)['name']),
                  artist: _text(_attributes(row)['artistName']),
                  cover: _picture(_attributes(row)['artwork']),
                  year: _year(_attributes(row)['releaseDate']),
                  count: _whole(_attributes(row)['trackCount']) ?? 0,
                  added: serviceDate(_attributes(row)['dateAdded']),
                ),
          ],
          total: page.total,
        ),
      );

  /// Apple gives the songs for one album to a request only.
  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async {
    final byId = {
      for (final album in albums)
        if (album.id.startsWith(_albumPrefix))
          album.id.substring(_albumPrefix.length): album,
    };
    final songs = <String, List<Map<String, dynamic>>>{};
    final waiting = byId.keys.toList();
    Future<void> read() async {
      while (waiting.isNotEmpty) {
        final id = waiting.removeAt(0);
        try {
          songs[id] = await _all(
            _uri('${await _place('albums', id)}/tracks', {'limit': '100'}),
          );
        } on ServiceException catch (error) {
          if (error.problem.passing) continue;
          // The others would fail too.
          waiting.clear();
          rethrow;
        }
      }
    }

    await Future.wait([for (var i = 0; i < sideBySide; i++) read()]);
    // One request for them all, as they are many.
    await _readCodes([for (final rows in songs.values) ...rows]);
    return [
      for (final MapEntry(key: id, value: album) in byId.entries)
        if (songs[id] case final rows?)
          album.copyWith(tracks: _tracks(rows, album: album)),
    ];
  }

  static Map<String, dynamic>? _relation(
    Map<String, dynamic> row,
    String name,
  ) => switch (row['relationships']) {
    final Map<String, dynamic> all => switch (all[name]) {
      final Map<String, dynamic> list => list,
      _ => null,
    },
    _ => null,
  };

  /// What came along with [row] as [name], with the pages that did not.
  Future<List<Map<String, dynamic>>> _related(
    Map<String, dynamic> row,
    String name,
  ) async {
    final list = _relation(row, name);
    if (list == null) return const [];
    final next = list['next'];
    return [
      ...serviceRows(list['data']),
      if (next is String && next.isNotEmpty)
        ...await _all(_uri('/').resolve(next)),
    ];
  }

  @override
  Stream<ServicePart<ServiceArtist>> artists() async* {
    const path = '/me/library/artists';
    try {
      await for (final page in _artists(
        _uri(path, {'limit': '100', 'include': 'catalog'}),
      )) {
        yield page;
      }
    } on ServiceException catch (error) {
      if (!error.problem.passing) rethrow;
      // The names alone, without the pictures of the catalog.
      yield* _artists(_uri(path, {'limit': '100'}));
    }
  }

  Stream<ServicePart<ServiceArtist>> _artists(Uri first) async* {
    await for (final page in _pages(first)) {
      yield (
        rows: [
          for (final row in page.rows)
            if (row['id'] case final String id)
              ServiceArtist(
                id: '${LibraryService.appleMusic.scheme}:artist:$id',
                name: _text(_attributes(row)['name']),
                picture: _picture(
                  _attributes(
                    serviceRows(_relation(row, 'catalog')?['data']).firstOrNull,
                  )['artwork'],
                ),
              ),
        ],
        total: page.total,
      );
    }
  }

  List<Track> _tracks(List<Map<String, dynamic>> rows, {ServiceAlbum? album}) =>
      [for (final row in rows) ?_track(row, _codes[_catalogId(row)], album)];

  /// A library's songs come without the code that names a recording, which
  /// finds the same song elsewhere. The catalog has it for the songs [rows].
  Future<void> _readCodes(List<Map<String, dynamic>> rows) async {
    final ids = {
      for (final row in rows)
        if (_catalogId(row) case final String id when !_codes.containsKey(id))
          id,
    }.toList();
    for (var start = 0; start < ids.length; start += 200) {
      final part = ids.sublist(start, math.min(start + 200, ids.length));
      try {
        final country = await _storefront();
        final answer = await _ask(
          'GET',
          _uri('/catalog/$country/songs', {
            'ids': part.join(','),
            'fields[songs]': 'isrc',
          }),
          attempts: 2,
        );
        for (final song in serviceRows(answer?['data'])) {
          final code = _text(_attributes(song)['isrc']);
          if (song['id'] case final String id when code.isNotEmpty) {
            _codes[id] = code;
          }
        }
      } on ServiceException catch (error) {
        // Songs without a code are still worth having.
        if (!error.problem.passing) rethrow;
      }
    }
  }

  @override
  Future<List<String?>> find(List<Track> tracks) async {
    final country = await _storefront();
    final found = [
      for (final track in tracks)
        RegExp(r'^apple-music:(\d+)$').firstMatch(track.id)?.group(1),
    ];
    final byCode = <String, List<int>>{};
    for (final (index, track) in tracks.indexed) {
      if (found[index] != null) continue;
      if (_codeOf(track) case final code?) (byCode[code] ??= []).add(index);
    }
    final codes = byCode.keys.toList();
    for (var start = 0; start < codes.length; start += 25) {
      final part = codes.sublist(start, math.min(start + 25, codes.length));
      final answer = await _ask(
        'GET',
        _uri('/catalog/$country/songs', {'filter[isrc]': part.join(',')}),
      );
      for (final song in serviceRows(answer?['data'])) {
        final code = _text(_attributes(song)['isrc']).toUpperCase();
        final id = song['id'];
        if (id is! String) continue;
        for (final index in byCode[code] ?? const <int>[]) {
          found[index] ??= id;
        }
      }
    }
    for (final (index, track) in tracks.indexed) {
      found[index] ??= await _search(country, track);
    }
    return found;
  }

  static final _code = RegExp(r'^[A-Z0-9]{12}$');

  /// The code of the recording, if it is one to ask for.
  static String? _codeOf(Track track) {
    final code = track.isrc?.trim().toUpperCase() ?? '';
    return _code.hasMatch(code) ? code : null;
  }

  Future<String?> _search(String country, Track track) async {
    if (plainTitle(track.name).isEmpty ||
        plainTitle(track.artistName).isEmpty) {
      return null;
    }
    final answer = await _ask(
      'GET',
      _uri('/catalog/$country/search', {
        'term': '${track.name} ${track.artistName}',
        'types': 'songs',
        'limit': '5',
      }),
    );
    final songs = switch (answer?['results']) {
      {'songs': {'data': final List<dynamic> list}} => list,
      _ => null,
    };
    return closestSong(track, [
      for (final song in serviceRows(songs))
        if (song['id'] case final String id)
          (
            id: id,
            name: _text(_attributes(song)['name']),
            artists: _text(
              _attributes(song)['artistName'],
            ).split(RegExp(r'\s*[,&]\s*')),
            seconds: switch (_attributes(song)['durationInMillis']) {
              final num millis => (millis / 1000).round(),
              _ => 0,
            },
          ),
    ]);
  }

  @override
  Future<void> createPlaylist(String name, List<String> songs) async {
    List<Map<String, String>> part(int start) => [
      for (final id in songs.skip(start).take(100)) {'id': id, 'type': 'songs'},
    ];
    final made = await _ask(
      'POST',
      _uri('/me/library/playlists'),
      body: {
        'attributes': {'name': name},
        'relationships': {
          'tracks': {'data': part(0)},
        },
      },
    );
    if (songs.length <= 100) return;
    final id = serviceRows(made?['data']).firstOrNull?['id'];
    if (id is! String) throw const ServiceException(ServiceProblem.unexpected);
    for (var start = 100; start < songs.length; start += 100) {
      await _ask(
        'POST',
        _uri('/me/library/playlists/${Uri.encodeComponent(id)}/tracks'),
        body: {'data': part(start)},
      );
    }
  }

  @override
  late final ServiceWriter writer = _AppleMusicWriter(this);

  @override
  ServiceEditor get editor => _AppleMusicEditor(this);

  @override
  ServiceFeeds get feeds => _AppleMusicFeeds(this);

  @override
  void close() => _web.close();
}

int? _whole(Object? value) => value is num ? value.toInt() : null;

String _text(Object? value) => value is String ? value.trim() : '';

String _year(Object? date) {
  final text = _text(date);
  return text.length >= 4 ? text.substring(0, 4) : '';
}

Map<String, dynamic> _attributes(Map<String, dynamic>? row) =>
    switch (row?['attributes']) {
      final Map<String, dynamic> about => about,
      _ => const {},
    };

/// The address of a picture, whose size Apple leaves open.
String? _picture(Object? artwork) {
  if (artwork is! Map) return null;
  final url = _text(artwork['url']);
  if (!url.startsWith('https://')) return null;
  int side(Object? value) =>
      value is num && value > 0 ? math.min(value.toInt(), 1000) : 1000;
  return url
      .replaceAll('{w}', '${side(artwork['width'])}')
      .replaceAll('{h}', '${side(artwork['height'])}')
      .replaceAll('{c}', 'bb')
      .replaceAll('{f}', 'jpg');
}

/// The number the shop has for a song of the library. Songs a person added
/// from a computer have none.
String? _catalogId(Map<String, dynamic> row) =>
    switch (_attributes(row)['playParams']) {
      _ when row['type'] == 'songs' => row['id'] as String?,
      {'catalogId': final String id} => id,
      _ => null,
    };

Track? _track(Map<String, dynamic> row, String? isrc, ServiceAlbum? album) {
  final about = _attributes(row);
  final name = _text(about['name']);
  if (name.isEmpty) return null;
  final millis = about['durationInMillis'];
  final catalogId = _catalogId(row);
  final date = _text(about['releaseDate']);
  final albumArtist = album?.artist ?? '';
  final count = album?.count ?? 0;
  return Track(
    id: '${LibraryService.appleMusic.scheme}:${catalogId ?? row['id'] ?? ''}',
    name: name,
    artistName: _text(about['artistName']),
    albumName: _text(about['albumName']),
    albumArtist: albumArtist.isEmpty ? null : albumArtist,
    coverUrl: _picture(about['artwork']) ?? album?.cover,
    isrc: isrc,
    externalUrl: catalogId == null
        ? null
        : 'https://music.apple.com/song/$catalogId',
    duration: millis is num ? (millis / 1000).round() : 0,
    trackNumber: _whole(about['trackNumber']),
    discNumber: _whole(about['discNumber']),
    releaseDate: date.isEmpty ? null : date,
    totalTracks: count > 0 ? count : null,
    explicit: about['contentRating'] == 'explicit' ? true : null,
  );
}
