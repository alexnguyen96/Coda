import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_episodes.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/wire_message.dart';
import 'package:mornye/services/song_credits.dart';
import 'package:mornye/services/spotify_connect/connect_cluster.dart';

part 'spotify_connect_calls.dart';
part 'spotify_library_editor.dart';
part 'spotify_library_writer.dart';
part 'spotify_song_facts.dart';
part 'spotify_song_files.dart';

/// Reads the library as Spotify's own apps do, which every account may, also
/// one that pays nothing.
///
/// Spotify documents none of this. The addresses and messages are those that
/// librespot (https://github.com/librespot-org/librespot) and Spotifly
/// (https://github.com/ralph/Spotifly) have written down.
class SpotifyLibraryClient implements ServiceClient, SpotifyEpisodes {
  SpotifyLibraryClient(this._pass, {ServiceHttp? web, DateTime Function()? now})
    : _web = web ?? ServiceHttp(),
      _now = now ?? DateTime.now;

  static const _host = 'spclient.wg.spotify.com';
  static const _json = 'application/json';
  static const _message = 'application/x-protobuf';
  static const _collectionMessage =
      'application/vnd.collection-v2.spotify.proto';

  /// How many songs or albums are asked about at once.
  static const _batch = 200;
  static const _playlistPage = 1000;
  static const _listPage = 120;

  /// So many albums or artists come at a time, to show them as they come.
  static const _part = 50;

  /// The most people whose names are looked up for one list of playlists.
  static const _mostOwners = 40;

  final SpotifyPass _pass;
  final ServiceHttp _web;
  final DateTime Function() _now;

  final _songs = <String, Track>{};
  Future<List<_Saved>>? _collection;

  /// When each saved thing was saved, in seconds.
  final _savedAt = <String, int>{};

  /// Whether Spotify still answers for many songs at once.
  bool _batches = true;

  /// The account as an address names it.
  late final _user = Uri.encodeComponent(_pass.session.user);

  Future<http.Response> _ask(
    String method,
    String path, {
    Map<String, String>? query,
    String accept = _json,
    String? type,
    List<int>? body,
    Map<String, String> headers = const {},
    int attempts = 4,
  }) async {
    final uri = Uri(
      scheme: 'https',
      host: _host,
      path: path,
      queryParameters: query,
    );
    http.Request build(String access, String? badge) {
      final request = http.Request(method, uri)
        ..headers['authorization'] = 'Bearer $access'
        ..headers['accept'] = accept
        ..headers.addAll(headers);
      if (badge != null) request.headers['client-token'] = badge;
      if (body != null) {
        request
          ..headers['content-type'] = type ?? accept
          ..bodyBytes = body;
      }
      return request;
    }

    final access = await _pass.access(_web);
    final badge = await _pass.badge(_web);
    var response = await _web.send(
      () => build(access, badge),
      attempts: attempts,
    );
    final noBadge = response.headers.containsKey('client-token-error');
    if (response.statusCode == 401 || response.statusCode >= 400 && noBadge) {
      final nextBadge = await _pass.badge(_web, refused: badge);
      final next = await _pass.access(_web, refused: noBadge ? null : access);
      response = await _web.send(
        () => build(next, nextBadge),
        attempts: attempts,
      );
    }
    final status = response.statusCode;
    if (status >= 200 && status < 300) return response;
    throw ServiceException(switch (status) {
      401 => ServiceProblem.signedOut,
      403 => ServiceProblem.refused,
      _ => ServiceProblem.unexpected,
    }, status);
  }

  Future<Map<String, dynamic>> _read(
    String path, [
    Map<String, String>? query,
  ]) async => ServiceHttp.json(await _ask('GET', path, query: query));

  Future<Map<String, dynamic>> _write(String path, Object? body) async =>
      ServiceHttp.json(
        await _ask('POST', path, body: utf8.encode(jsonEncode(body))),
      );

  static T _parse<T>(http.Response response, T Function(WireMessage) read) {
    try {
      return read(WireMessage.parse(response.bodyBytes));
    } on FormatException {
      throw ServiceException(ServiceProblem.unexpected, response.statusCode);
    }
  }

  // People

  Future<String?> _nameOf(String user) async {
    if (user == 'spotify') return 'Spotify';
    try {
      final profile = await _read(
        '/user-profile-view/v3/profile/${Uri.encodeComponent(user)}',
        const {'playlist_limit': '0', 'artist_limit': '0'},
      );
      final name = profile['name'];
      return name is String && name.trim().isNotEmpty ? name.trim() : null;
    } on ServiceException catch (error) {
      // Not everyone shows a profile.
      if (error.problem.passing || error.problem == ServiceProblem.refused) {
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<String> account() async {
    if (_user.isEmpty) throw const ServiceException(ServiceProblem.nameless);
    final name = await _nameOf(_pass.session.user);
    // A list everyone has, so that a sign-in without use is told at once.
    await _read('/playlist/v2/user/$_user/rootlist', const {
      'from': '0',
      'length': '1',
    });
    return name ?? _pass.session.user;
  }

  // Playlists

  @override
  Future<List<ServicePlaylist>> playlists() async {
    final listed = <(String, Map<String, dynamic>)>[];
    for (var from = 0; ;) {
      final list = await _read('/playlist/v2/user/$_user/rootlist', {
        'decorate': 'revision,attributes,length,owner',
        'from': '$from',
        'length': '$_listPage',
      });
      final (rows, about) = switch (list['contents']) {
        {'items': final List<dynamic> rows, 'metaItems': final List<dynamic> a}
            when rows.length == a.length =>
          (rows, a),
        // A page that lost a part would look like playlists taken away.
        {'items': [_, ...]} => throw const ServiceException(
          ServiceProblem.unexpected,
        ),
        _ => (const <dynamic>[], const <dynamic>[]),
      };
      for (final (index, row) in rows.indexed) {
        // The rows between are the starts and ends of folders. One without
        // attributes is a playlist that is gone.
        if (row case {'uri': final String uri} when _isPlaylist(uri)) {
          if (about[index] case {'attributes': Map<String, dynamic>()}) {
            listed.add((uri.split(':').last, about[index]));
          }
        }
      }
      from += rows.length;
      final total = list['length'];
      if (rows.isEmpty || total is! int || from >= total) break;
    }
    final names = <String, String?>{};
    for (final (_, about) in listed) {
      final owner = about['ownerUsername'];
      if (owner is! String || names.containsKey(owner)) continue;
      if (names.length < _mostOwners) names[owner] = await _nameOf(owner);
    }
    return [
      ?await _liked(),
      for (final (id, about) in listed)
        ServicePlaylist(
          id: id,
          name: _text((about['attributes'] as Map)['name']),
          owner: names[about['ownerUsername']] ?? '',
          cover: _cover(about['attributes'] as Map),
          count: about['length'] is int ? about['length'] as int : 0,
          editable:
              about['ownerUsername'] == _pass.session.user ||
              (about['attributes'] as Map)['collaborative'] == true,
          revision: about['revision'] as String?,
        ),
    ];
  }

  /// Old ones have their owner in the address.
  static bool _isPlaylist(String uri) =>
      uri.startsWith('spotify:') && uri.contains(':playlist:');

  /// The picture a playlist was given; most have none. The sizes have names
  /// here in place of numbers.
  static String? _cover(Map<dynamic, dynamic> attributes) {
    final byName = {
      for (final size in serviceRows(attributes['pictureSize']))
        if (size case {
          'targetName': final String name,
          'url': final String url,
        } when url.startsWith('https://'))
          name: url,
    };
    return byName['large'] ??
        byName['xlarge'] ??
        byName['default'] ??
        byName.values.firstOrNull ??
        _pictureNamed(attributes['picture']);
  }

  /// The address of the picture with the 20 bytes [name], as some lists have
  /// it in place of the sizes.
  static String? _pictureNamed(Object? name) {
    if (name is! String || name.isEmpty) return null;
    try {
      final bytes = base64.decode(base64.normalize(name));
      return bytes.length == 20 ? _image(bytes) : null;
    } on FormatException {
      return null;
    }
  }

  static String _image(List<int> name) => [
    'https://i.scdn.co/image/',
    for (final byte in name) byte.toRadixString(16).padLeft(2, '0'),
  ].join();

  Future<ServicePlaylist?> _liked() async {
    final songs = await _saved('track');
    if (songs.isEmpty) return null;
    return ServicePlaylist(
      id: SpotifyClient.likedId,
      name: 'Liked Songs',
      count: songs.length,
      revision: '${sha1.convert(utf8.encode(songs.join()))}',
    );
  }

  @override
  int get sideBySide => 1;

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    if (playlist.id == SpotifyClient.likedId) {
      return _tracks(await _saved('track'));
    }
    final uris = <String>[];
    try {
      for (var total = 1; uris.length < total;) {
        final list = await _read('/playlist/v2/playlist/${playlist.id}', {
          'decorate': 'revision,length',
          'from': '${uris.length}',
          'length': '$_playlistPage',
        });
        final before = uris.length;
        if (list['contents'] case {'items': final List<dynamic> rows}) {
          uris.addAll([
            for (final row in rows)
              if (row case {'uri': final String uri}) uri else '',
          ]);
        }
        if (uris.length == before) break;
        total = list['length'] is int ? list['length'] as int : 0;
      }
    } on ServiceException catch (error) {
      if (error.status == 403 || error.status == 404) return null;
      rethrow;
    }
    return _tracks(uris);
  }

  // What the person has saved

  /// The addresses of the saved things of [kind], newest first.
  Future<List<String>> _saved(String kind) async {
    final all = kind == 'artist'
        ? await _readSet('artist')
        // Songs and albums are kept together.
        : await (_collection ??= _readSet('collection'));
    return [
      for (final item in all)
        if (item.uri.startsWith('spotify:$kind:')) item.uri,
    ];
  }

  DateTime? _added(String uri) => switch (_savedAt[uri]) {
    final int at when at > 0 => DateTime.fromMillisecondsSinceEpoch(
      at * 1000,
      isUtc: true,
    ),
    _ => null,
  };

  Future<List<_Saved>> _readSet(String set) async {
    final items = <_Saved>[];
    var next = '';
    do {
      final body = WireWriter()
        ..text(1, _pass.session.user)
        ..text(2, set);
      if (next.isNotEmpty) body.text(3, next);
      body.number(4, 2000);
      final response = await _ask(
        'POST',
        '/collection/v2/paging',
        accept: _collectionMessage,
        body: body.take(),
      );
      final page = _parse(
        response,
        (page) => (
          items: [
            for (final item in page.messages(1))
              if (!item.flag(3)) (uri: item.text(1), added: item.number(2)),
          ],
          next: page.has(1) ? page.text(2) : '',
        ),
      );
      items.addAll(page.items);
      next = page.next == next ? '' : page.next;
    } while (next.isNotEmpty);
    for (final item in items) {
      _savedAt[item.uri] = item.added;
    }
    // They come in the order of their addresses.
    items.sort((a, b) {
      final byTime = b.added.compareTo(a.added);
      return byTime != 0 ? byTime : a.uri.compareTo(b.uri);
    });
    return items;
  }

  /// What is saved of [kind], read by [read] a part after the other.
  Stream<ServicePart<T>> _parts<T>(
    String kind,
    Future<List<T>> Function(List<String> uris) read,
  ) async* {
    final uris = await _saved(kind);
    for (var start = 0; start < uris.length; start += _part) {
      yield (
        rows: await read(uris.sublist(start, min(start + _part, uris.length))),
        total: uris.length,
      );
    }
  }

  @override
  Stream<ServicePart<ServiceAlbum>> albums() => _parts('album', _albums);

  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async =>
      albums;

  Future<List<ServiceAlbum>> _albums(List<String> uris) async {
    final found = await _about(_Kind.album, uris);
    final songs = {
      for (final MapEntry(key: uri, value: album) in found.entries)
        uri: [
          for (final disc in album.messages(11))
            for (final song in disc.messages(3))
              if (spotifyId(song.bytes(1)) case final id?) 'spotify:track:$id',
        ],
    };
    await _tracks([...songs.values.expand((uris) => uris)]);
    return [
      for (final uri in uris)
        if (found[uri] case final album? when album.text(2).isNotEmpty)
          ServiceAlbum(
            id: uri,
            name: album.text(2),
            artist: _names(album.messages(3)),
            cover: _picture(album),
            year: _date(album)?.substring(0, 4) ?? '',
            added: _added(uri),
            tracks: [
              for (final song in songs[uri]!)
                ?_songs[song]?.copyWith(
                  albumArtist: _names(album.messages(3)),
                  releaseDate: _date(album),
                  albumType: _albumTypes[album.number(4)],
                  totalTracks: songs[uri]!.length,
                ),
            ],
          ),
    ];
  }

  @override
  Stream<ServicePart<ServiceArtist>> artists() => _parts('artist', _artists);

  Future<List<ServiceArtist>> _artists(List<String> uris) async {
    final found = await _about(_Kind.artist, uris);
    return [
      for (final uri in uris)
        if (found[uri] case final artist? when artist.text(2).isNotEmpty)
          ServiceArtist(
            id: uri,
            name: artist.text(2),
            picture: _picture(artist, older: 11),
            added: _added(uri),
          ),
    ];
  }

  // Songs, albums and artists by their addresses

  /// The songs at [uris] in order, without those Spotify no longer has.
  Future<List<Track>> _tracks(List<String> uris) async {
    final wanted = {
      for (final uri in uris)
        if (uri.startsWith('spotify:track:') && !_songs.containsKey(uri)) uri,
    };
    final found = await _about(_Kind.track, wanted);
    for (final MapEntry(key: uri, value: song) in found.entries) {
      if (_song(uri, song) case final track?) _songs[uri] = track;
    }
    return [for (final uri in uris) ?_songs[uri] ?? _ownFile(uri)];
  }

  Future<Map<String, WireMessage>> _about(
    _Kind kind,
    Iterable<String> uris,
  ) async {
    final all = [...uris];
    final found = <String, WireMessage>{};
    for (var start = 0; start < all.length; start += _batch) {
      final some = all.sublist(start, min(start + _batch, all.length));
      if (_batches) {
        try {
          found.addAll(await _aboutMany(kind, some));
          continue;
        } on ServiceException catch (error) {
          if (error.problem != ServiceProblem.unexpected &&
              error.problem != ServiceProblem.refused) {
            rethrow;
          }
          _batches = false;
        }
      }
      for (final uri in some) {
        if (await _aboutOne(kind, uri) case final message?) {
          found[uri] = message;
        }
      }
    }
    return found;
  }

  Future<Map<String, WireMessage>> _aboutMany(
    _Kind kind,
    List<String> uris,
  ) async {
    final body = WireWriter();
    for (final uri in uris) {
      body.message(2, (entity) {
        entity
          ..text(1, uri)
          ..message(2, (query) => query.number(1, kind.number));
      });
    }
    final response = await _ask(
      'POST',
      '/extended-metadata/v0/extended-metadata',
      accept: _message,
      body: body.take(),
    );
    return _parse(response, (answer) {
      if (!answer.has(2)) throw const FormatException('Nothing in it');
      return {
        for (final list in answer.messages(2))
          if (list.number(2) == kind.number)
            for (final entity in list.messages(3))
              if (entity.has(3))
                entity.text(2): WireMessage.parse(entity.message(3).bytes(2)),
      };
    });
  }

  Future<WireMessage?> _aboutOne(_Kind kind, String uri) async {
    final id = spotifyHexId(uri.split(':').last);
    if (id == null) return null;
    try {
      final response = await _ask(
        'GET',
        '/metadata/4/${kind.name}/$id',
        query: const {'market': 'from_token'},
        accept: _message,
      );
      return _parse<WireMessage>(response, (message) => message);
    } on ServiceException catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
  }

  static const _albumTypes = {
    1: 'album',
    2: 'single',
    3: 'compilation',
    4: 'ep',
  };

  static Track? _song(String uri, WireMessage song) {
    final name = song.text(2).trim();
    if (name.isEmpty) return null;
    final album = song.message(3);
    final by = _names(album.messages(3));
    final number = song.signed(5), disc = song.signed(6);
    return Track(
      id: uri,
      name: name,
      artistName: _names(song.messages(4)),
      albumName: album.text(2).trim(),
      albumArtist: by.isEmpty ? null : by,
      coverUrl: _picture(album),
      isrc: song
          .messages(10)
          .where((code) => code.text(1).toLowerCase() == 'isrc')
          .firstOrNull
          ?.text(2)
          .toUpperCase(),
      externalUrl: 'https://open.spotify.com/track/${uri.split(':').last}',
      duration: (song.signed(7) / 1000).round(),
      trackNumber: number > 0 ? number : null,
      discNumber: disc > 0 ? disc : null,
      releaseDate: _date(album),
      albumType: _albumTypes[album.number(4)],
      explicit: song.has(9) ? song.flag(9) : null,
    );
  }

  /// A file the person added to Spotify, of which the address tells all.
  static Track? _ownFile(String uri) {
    if (!uri.startsWith('spotify:local:')) return null;
    final parts = uri.split(':').skip(2).map((part) {
      try {
        return Uri.decodeQueryComponent(part).trim();
      } on ArgumentError {
        return part;
      }
    }).toList();
    if (parts.length != 4 || parts[2].isEmpty) return null;
    return Track(
      id: uri,
      name: parts[2],
      artistName: parts[0],
      albumName: parts[1],
      duration: int.tryParse(parts[3]) ?? 0,
    );
  }

  static String _names(Iterable<WireMessage> artists) => [
    for (final artist in artists) artist.text(2).trim(),
  ].where((name) => name.isNotEmpty).join(', ');

  /// As much of the day as Spotify knows.
  static String? _date(WireMessage album) {
    final date = album.message(6);
    final year = date.signed(1), month = date.signed(2), day = date.signed(3);
    if (year <= 0) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    return [
      year.toString().padLeft(4, '0'),
      if (month > 0) two(month),
      if (month > 0 && day > 0) two(day),
    ].join('-');
  }

  /// The largest picture of an album or an artist, whose [older] field has
  /// them when the common one is empty.
  static String? _picture(WireMessage of, {int older = 9}) {
    final images = [...of.message(17).messages(1), ...of.messages(older)];
    WireMessage? best;
    for (final image in images) {
      if (image.bytes(1).isEmpty) continue;
      if (best == null || image.signed(3) > best.signed(3)) best = image;
    }
    return best == null ? null : _image(best.bytes(1));
  }

  // Copying a playlist to Spotify

  @override
  Future<List<String?>> find(List<Track> tracks) async {
    final candidates = <List<String>>[
      for (final track in tracks)
        track.id.startsWith('spotify:track:')
            ? [track.id]
            : await _search('${track.name} ${track.artistName}'),
    ];
    await _tracks([...candidates.expand((uris) => uris)]);
    return [
      for (final (index, track) in tracks.indexed)
        track.id.startsWith('spotify:track:')
            ? track.id
            : _match(track, candidates[index]),
    ];
  }

  String? _match(Track track, List<String> uris) {
    final songs = [for (final uri in uris) ?_songs[uri]];
    final isrc = track.isrc?.trim().toUpperCase() ?? '';
    final byCode = isrc.isEmpty
        ? null
        : songs.where((song) => song.isrc == isrc).firstOrNull;
    if (byCode != null) return byCode.id;
    return closestSong(track, [
      for (final song in songs)
        (
          id: song.id,
          name: song.name,
          artists: song.artistName.split(', '),
          seconds: song.duration,
        ),
    ]);
  }

  /// The first songs Spotify would play for [words].
  Future<List<String>> _search(String words) async {
    final query = words.trim();
    if (query.isEmpty) return const [];
    final context = await _read(
      '/context-resolve/v1/spotify:search:'
      '${Uri.encodeQueryComponent(query)}',
    );
    return [
      for (final page in serviceRows(context['pages']))
        for (final song in serviceRows(page['tracks']))
          if (song['uri'] case final String uri
              when uri.startsWith('spotify:track:'))
            uri.split('?').first,
    ].take(10).toList();
  }

  /// Spotify's own apps look for episodes where this client cannot; the
  /// public interface takes the same sign-in.
  @override
  Future<String?> findEpisode({
    required String title,
    required String show,
    required Duration length,
  }) async {
    final access = await _pass.access(_web);
    final response = await _web.send(
      () =>
          http.Request('GET', spotifyEpisodeSearch(title, show))
            ..headers['authorization'] = 'Bearer $access',
    );
    if (response.statusCode != 200) {
      throw ServiceException(ServiceProblem.unexpected, response.statusCode);
    }
    return spotifyEpisodeIn(
      ServiceHttp.json(response),
      title: title,
      length: length,
    );
  }

  @override
  Future<void> createPlaylist(String name, List<String> songs) async {
    // It shows once it is whole.
    final uri = await _writer._make(name);
    await _writer.addSongs(uri.split(':').last, songs);
    await _writer._show(uri);
  }

  late final _writer = _SpotifyLibraryWriter(this);

  @override
  ServiceWriter get writer => _writer;

  @override
  ServiceEditor get editor => _SpotifyLibraryEditor(this);

  Future<void> _add(
    String path,
    List<String> uris, {
    required bool last,
  }) async {
    final time = '${_now().millisecondsSinceEpoch}';
    await _ask(
      'POST',
      path,
      body: utf8.encode(
        jsonEncode({
          'deltas': [
            {
              'ops': [
                {
                  'kind': 'ADD',
                  'add': {
                    'items': [
                      for (final uri in uris)
                        {
                          'uri': uri,
                          'attributes': {
                            'timestamp': time,
                            // Only a playlist can be shown to others.
                            if (!last) 'public': false,
                          },
                        },
                    ],
                    last ? 'addLast' : 'addFirst': true,
                  },
                },
              ],
              'info': {
                'source': {'client': 'WEBPLAYER'},
              },
            },
          ],
        }),
      ),
    );
  }

  @override
  void close() => _web.close();
}

typedef _Saved = ({String uri, int added});

enum _Kind {
  artist(8),
  album(9),
  track(10),

  /// The files a song plays from, where it does not list them itself.
  files(5);

  const _Kind(this.number);

  /// What the service calls it when asked about many.
  final int number;
}

String _text(Object? value) => value is String ? value.trim() : '';
