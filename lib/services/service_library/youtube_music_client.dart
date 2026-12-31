import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/models/service_feed.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/library_twins.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/youtube_music_pages.dart';

part 'youtube_music_editor.dart';
part 'youtube_music_feeds.dart';
part 'youtube_music_writer.dart';

/// The sign-in at YouTube Music, which stays in the web view that the person
/// signs in on. Its own player there has the same one.
class YouTubeMusicSignIn {
  const YouTubeMusicSignIn(this._page);

  final PlayerPage _page;

  static final site = Uri.https('music.youtube.com', '/');

  /// Comes back to [site] once the person is signed in.
  static final address = Uri.https('accounts.google.com', '/ServiceLogin', {
    'service': 'youtube',
    'continue':
        '${Uri.https('www.youtube.com', '/signin', {'action_handle_signin': 'true', 'app': 'desktop', 'next': '$site'})}',
  });

  /// Shared with the player of the extension of the same name.
  static final rules = PageRules(
    account: LibraryService.youtubeMusic.scheme,
    blocked: advertHosts,
  );

  /// Whether the phone can show the page to sign in on.
  bool get offered => _page.offered;

  /// What the page sends to [site]. It lives there only, as Google changes
  /// parts of it all the time.
  Future<String?> cookies() async {
    try {
      return await _page.cookies(rules.account, site);
    } on PlatformException {
      // The web view is being updated.
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> get done async {
    final cookies = await this.cookies();
    return cookies != null && _keyIn(cookies) != null;
  }

  /// Closes the page after the visit.
  Future<void> leave() async {
    try {
      await _page.close();
    } on PlatformException {
      // There is no page then.
    }
  }

  Future<void> forget() async {
    try {
      await _page.forget(rules.account, [
        site,
        address,
        Uri.https('www.youtube.com'),
        Uri.https('www.google.com'),
      ]);
    } on PlatformException {
      // The phone has no web view.
    }
  }

  /// The cookie the website signs its requests with.
  static String? _keyIn(String cookies) {
    final named = <String, String>{
      for (final cookie in cookies.split(';'))
        if (cookie.indexOf('=') case final at when at > 0)
          cookie.substring(0, at).trim(): cookie.substring(at + 1).trim(),
    };
    final key = named['SAPISID'] ?? named['__Secure-3PAPISID'] ?? '';
    return key.isEmpty ? null : key;
  }
}

/// Reads the library as the website of YouTube Music does, with the sign-in
/// of its page.
///
/// YouTube documents none of this. What the addresses are called is written
/// down in ytmusicapi (https://github.com/sigma67/ytmusicapi).
class YouTubeMusicClient implements ServiceClient {
  YouTubeMusicClient({
    required this.cookies,
    ServiceHttp? web,
    DateTime Function()? now,
  }) : _web = web ?? ServiceHttp(),
       _now = now ?? DateTime.now;

  /// Gives the sign-in, asked for with every request as it changes.
  final Future<String?> Function() cookies;
  final ServiceHttp _web;
  final DateTime Function() _now;

  static final _origin = YouTubeMusicSignIn.site.origin;
  static const _client = (name: 'WEB_REMIX', version: '1.20261216.01.00');

  /// The songs with a thumb up.
  static const likedId = 'LM';

  /// Lists YouTube Music makes of podcasts, which are no music.
  static final _spoken = RegExp(r'^VL(?:SE|RDPN)$');

  /// A list this long has no end.
  static const _mostPages = 200;

  /// The answer to [body] at [path]. Null for a page that does not exist.
  Future<PagePart?> _ask(
    String path,
    Map<String, Object?> body, {
    Map<String, String> query = const {},
  }) async {
    final cookies = await this.cookies() ?? '';
    final key = YouTubeMusicSignIn._keyIn(cookies);
    if (key == null) throw const ServiceException(ServiceProblem.signedOut);
    final uri = Uri.https(YouTubeMusicSignIn.site.host, '/youtubei/v1/$path', {
      'prettyPrint': 'false',
      ...query,
    });
    final response = await _web.send(() {
      final time = _now().millisecondsSinceEpoch ~/ 1000;
      final hash = sha1.convert(utf8.encode('$time $key $_origin'));
      return http.Request('POST', uri)
        ..followRedirects = false
        ..headers.addAll({
          'authorization': 'SAPISIDHASH ${time}_$hash',
          'content-type': 'application/json',
          'cookie': cookies,
          'origin': _origin,
          'referer': '$_origin/',
          'user-agent':
              'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36',
          'x-goog-authuser': '0',
          'x-origin': _origin,
        })
        ..body = jsonEncode({
          // The pages are only understood in this language.
          'context': {
            'client': {
              'clientName': _client.name,
              'clientVersion': _client.version,
              'hl': 'en',
            },
          },
          ...body,
        });
    });
    final status = response.statusCode;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw ServiceException(switch (status) {
        401 || 403 => ServiceProblem.signedOut,
        _ => ServiceProblem.unexpected,
      }, status);
    }
    final answer = ServiceHttp.json(response);
    // Guests get an answer too, with nothing of anybody's in it.
    final told = partAt<List<Object?>>(answer, const [
      'responseContext',
      'serviceTrackingParams',
    ]);
    for (final group in serviceRows(told)) {
      for (final param in serviceRows(group['params'])) {
        if (param case {'key': 'logged_in', 'value': '0'}) {
          throw const ServiceException(ServiceProblem.signedOut);
        }
      }
    }
    return answer;
  }

  /// The answer to [body] at [path], which has to be there.
  Future<PagePart> _do(String path, Map<String, Object?> body) async =>
      await _ask(path, body) ??
      (throw const ServiceException(ServiceProblem.unexpected, 404));

  /// Does [actions] to [playlist], one after the other.
  Future<void> _edit(
    String playlist,
    List<Map<String, Object?>> actions,
  ) async {
    final done = await _do('browse/edit_playlist', {
      'playlistId': playlist,
      'actions': actions,
    });
    final status = done['status'];
    if (status != null && status != 'STATUS_SUCCEEDED') {
      throw const ServiceException(ServiceProblem.unexpected);
    }
  }

  /// [name] as a playlist can have it.
  static String _title(String name) {
    // These two are not allowed.
    final title = name.replaceAll(RegExp('[<>]'), '').trim();
    return title.isEmpty ? LibraryService.youtubeMusic.label : title;
  }

  /// What a list can be on a page. The songs suggested for a playlist stand
  /// outside it.
  static const _lists = [
    'musicPlaylistShelfRenderer',
    'gridRenderer',
    'musicShelfRenderer',
  ];

  /// The list on page [id] with its rest, a part after the other. Without
  /// one the page itself comes, and nothing for a page that does not exist.
  Stream<({Object part, bool isList})> _parts(String id) async* {
    final first = await _ask('browse', {'browseId': id});
    if (first == null) return;
    final list = _lists
        .map((name) => partsCalled(name, first['contents']))
        .firstWhere((found) => found.isNotEmpty, orElse: () => const []);
    if (list.isEmpty) {
      yield (part: first, isList: false);
      return;
    }
    yield (part: [PageHeader.nodeOf(first), ...list], isList: true);
    var rest = pageRest(list);
    // A list that leads back to itself would never end.
    final seen = <String>{};
    while (rest != null && seen.add(rest) && seen.length < _mostPages) {
      final next = await _more(rest);
      final Object? part =
          next?['onResponseReceivedActions'] ?? next?['continuationContents'];
      // It would look as if the rest had been taken out.
      if (part == null) throw const ServiceException(ServiceProblem.unexpected);
      yield (part: part, isList: true);
      rest = pageRest(part);
    }
  }

  /// What follows a part that led to [rest].
  Future<PagePart?> _more(String rest) => _ask(
    'browse',
    {'continuation': rest},
    query: {'ctoken': rest, 'continuation': rest, 'type': 'next'},
  );

  /// Fails for a page that has no list and does not say so.
  static void _checkEmpty(Object page) {
    if (partCalled('messageRenderer', page) == null) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
  }

  /// The things on the library page [id], a part after the other.
  Stream<ServicePart<PageEntry>> _entries(
    String id,
    bool Function(PageEntry entry) where,
  ) async* {
    await for (final (:part, :isList) in _parts(id)) {
      if (!isList) _checkEmpty(part);
      yield (rows: PageEntry.all(part).where(where).toList(), total: null);
    }
  }

  @override
  Future<String> account() async {
    final answer = await _ask('account/account_menu', const {});
    final header = partCalled('activeAccountHeaderRenderer', answer);
    final name = pageText(header?['accountName']);
    if (name.isNotEmpty) return name;
    final handle = pageText(header?['channelHandle']);
    return handle.isEmpty ? LibraryService.youtubeMusic.label : handle;
  }

  @override
  Future<List<ServicePlaylist>> playlists() async => [
    await for (final part in _entries(
      'FEmusic_liked_playlists',
      (entry) => entry.isPlaylist && !_spoken.hasMatch(entry.id),
    ))
      for (final entry in part.rows)
        ServicePlaylist(
          id: entry.id.substring(2),
          name: entry.name,
          owner: entry.owner,
          cover: entry.picture,
          count: entry.songs,
          editable: entry.isEditable,
        ),
  ];

  @override
  int get sideBySide => 3;

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    List<Track>? songs;
    var said = 0;
    await for (final (:part, :isList) in _parts('VL${playlist.id}')) {
      if (!isList) _checkEmpty(part);
      if (songs == null) said = PageHeader.of(part)?.songs ?? 0;
      (songs ??= []).addAll([
        if (isList)
          for (final song in pageSongs(part)) song.track,
      ]);
    }
    // Songs that are there and not understood would look taken out.
    if (songs != null && songs.isEmpty && said > 0) {
      throw const ServiceException(ServiceProblem.unexpected);
    }
    return songs;
  }

  static final _albumPrefix = '${LibraryService.youtubeMusic.scheme}:album:';

  @override
  Stream<ServicePart<ServiceAlbum>> albums() =>
      _entries('FEmusic_liked_albums', (entry) => entry.isAlbum).map(
        (part) => (
          rows: [
            for (final entry in part.rows)
              ServiceAlbum(
                id: '$_albumPrefix${entry.id}',
                name: entry.name,
                artist: entry.artists.names,
                cover: entry.picture,
                year: entry.year,
              ),
          ],
          total: part.total,
        ),
      );

  /// Works on [items] a few at a time. Passes over what the service fails at
  /// where the rest may still work.
  Future<void> _each<T>(
    List<T> items,
    Future<void> Function(T item) use,
  ) async {
    final waiting = items.toList();
    Future<void> work() async {
      while (waiting.isNotEmpty) {
        try {
          await use(waiting.removeAt(0));
        } on ServiceException catch (error) {
          if (error.problem.passing) continue;
          waiting.clear();
          rethrow;
        }
      }
    }

    await Future.wait([for (var i = 0; i < sideBySide; i++) work()]);
  }

  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async {
    final read = <String, List<Track>>{};
    await _each(albums, (album) async {
      if (!album.id.startsWith(_albumPrefix)) return;
      final songs = await _albumSongs(album);
      if (songs != null) read[album.id] = songs;
    });
    return [
      for (final album in albums)
        if (read[album.id] case final songs?) album.copyWith(tracks: songs),
    ];
  }

  Future<List<Track>?> _albumSongs(ServiceAlbum album) async {
    final id = album.id.substring(_albumPrefix.length);
    final page = await _ask('browse', {'browseId': id});
    if (page == null) return null;
    final songs = await _recordings(
      page,
      pageSongs(partCalled('musicShelfRenderer', page)),
    );
    if (songs.isEmpty) throw const ServiceException(ServiceProblem.unexpected);
    final whole = PageHeader.of(page)?.songs ?? 0;
    return [
      for (final (index, song) in songs.indexed)
        song.copyWith(
          artistName: song.artistName.isEmpty ? album.artist : null,
          albumName: album.name,
          albumId: id,
          albumArtist: album.artist,
          coverUrl: album.cover ?? song.coverUrl,
          releaseDate: album.year.isEmpty ? null : album.year,
          trackNumber: song.trackNumber ?? index + 1,
          totalTracks: whole > songs.length ? whole : songs.length,
        ),
    ];
  }

  /// An album page names the videos of songs that have one. The list behind
  /// the album has the recordings of the album, in the same order.
  Future<List<Track>> _recordings(PagePart page, List<PageSong> songs) async {
    final own = [for (final song in songs) song.track];
    final list = RegExp(r'[?&]list=(OLAK5uy_[\w-]+)')
        .firstMatch(
          partAt<String>(page, const [
                'microformat',
                'microformatDataRenderer',
                'urlCanonical',
              ]) ??
              '',
        )
        ?.group(1);
    if (list == null || !songs.any((song) => song.isVideo)) return own;
    final List<PageSong> audio;
    try {
      audio = pageSongs(
        partsCalled(
          'musicPlaylistShelfRenderer',
          await _ask('browse', {'browseId': 'VL$list'}),
        ),
      );
    } on ServiceException catch (error) {
      if (!error.problem.passing) rethrow;
      return own;
    }
    return [
      for (final (index, song) in own.indexed)
        if (index < audio.length &&
            !audio[index].isVideo &&
            plainTitle(audio[index].track.name) == plainTitle(song.name))
          audio[index].track.copyWith(trackNumber: song.trackNumber)
        else
          song,
    ];
  }

  /// Those the person follows. Others only have songs in the library.
  @override
  Stream<ServicePart<ServiceArtist>> artists() =>
      _entries('FEmusic_library_corpus_artists', (entry) => entry.isArtist).map(
        (part) => (
          rows: [
            for (final entry in part.rows)
              ServiceArtist(
                id:
                    '${LibraryService.youtubeMusic.scheme}:artist:'
                    '${entry.id.replaceFirst('MPLA', '')}',
                name: entry.name,
                picture: entry.picture,
              ),
          ],
          total: part.total,
        ),
      );

  /// What only songs, only albums or only artists are searched with.
  static const _only = (
    songs: 'EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D',
    albums: 'EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D',
    artists: 'EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D',
  );

  Future<Object?> _search(String words, String only) =>
      _ask('search', {'query': words, 'params': only});

  /// What this service calls [track], if it is from here.
  static String? _ownId(Track track) =>
      track.source == LibraryService.youtubeMusic.scheme &&
          isYouTubeSongId(track.id)
      ? track.id
      : null;

  @override
  Future<List<String?>> find(List<Track> tracks) async {
    final found = [for (final track in tracks) _ownId(track)];
    final fails = <ServiceException>[];
    await _each([for (final (index, _) in tracks.indexed) index], (
      index,
    ) async {
      final track = tracks[index];
      if (found[index] != null ||
          plainTitle(track.name).isEmpty ||
          plainTitle(track.artistName).isEmpty) {
        return;
      }
      try {
        final answer = await _search(
          '${track.name} ${track.artistName}',
          _only.songs,
        );
        found[index] = closestSong(track, [
          for (final song in pageSongs(answer).take(8))
            (
              id: song.track.id,
              name: song.track.name,
              artists: song.track.artistName.split(', '),
              seconds: song.track.duration,
            ),
        ]);
      } on ServiceException catch (error) {
        // It would count as a song the service does not have.
        fails.add(error);
        rethrow;
      }
    });
    if (fails.firstOrNull case final fail?) throw fail;
    return found;
  }

  @override
  Future<void> createPlaylist(String name, List<String> songs) async =>
      writer.addSongs(await writer.makePlaylist(name), songs);

  @override
  ServiceWriter get writer => _YouTubeMusicWriter(this);

  @override
  ServiceEditor get editor => _YouTubeMusicEditor(this);

  @override
  ServiceFeeds get feeds => _YouTubeMusicFeeds(this);

  @override
  void close() => _web.close();
}
