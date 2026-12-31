part of 'spotify_library_client.dart';

/// Reads the pages Spotify's web player makes for the person.
///
/// The web player does not say what it wants to know of a thing. It names a
/// question Spotify has kept, and the hash of it.
class _SpotifyFeeds implements ServiceFeeds {
  const _SpotifyFeeds(this._client);

  final SpotifyLibraryClient _client;

  static const _host = 'api-partner.spotify.com';

  /// The hashes of the web player of 2026-12-31. Spotify goes on answering
  /// to old ones for a while; then the new ones are read from its script.
  static const _shipped = {
    'home': 'b15801631eddd11480e2ffff75f2e7e68678c3f2fa4e9893829ee6b7dff1ff0b',
    'recents':
        '94be830be40f0f3759ef83a4ea6e4dd1bef1f6108f7502c11ee1fa7fb1bb1658',
    'queryWhatsNewFeed':
        'd889c8c936ab192af8ced595427f5ba2acdf63478fdc0a181c8d477f8322630e',
    'userTopContent':
        '61b7353d3625780022dbc63d459eb64cd609e7e5e2a820f9160d65030efe2e15',
  };

  /// Newer ones, kept until the app ends.
  static final _renewed = <String, String>{};

  static const _shelfSize = 20;
  static const _pageSize = 50;

  /// How far back [ServicePage.most] can look, the first by itself.
  static const _spans = ['SHORT_TERM', 'MID_TERM', 'LONG_TERM'];

  @override
  Future<ServiceFeed> read(ServicePage page, {String? topic, String? rest}) {
    final from = int.tryParse(rest ?? '') ?? 0;
    return switch (page) {
      ServicePage.home => _home(topic ?? ''),
      ServicePage.recent => _recent(from),
      ServicePage.releases => _releases(from),
      ServicePage.most => _most(topic ?? _spans.first),
    };
  }

  Future<ServiceFeed> _home(String topic) async {
    final home = _map(
      (await _query('home', {
        'timeZone': _zone(DateTime.now().timeZoneOffset),
        'sp_t': '',
        'facet': topic,
        'sectionItemsLimit': _shelfSize,
        'homeEndUserIntegration': 'INTEGRATION_WEB_PLAYER',
        'includeEpisodeContentRatingsV2': true,
        'includeHomeChapterVideoCards': false,
      }))['home'],
    );
    final greeting = _label(home['greeting']);
    var feed = ServiceFeed(
      shelves: const [],
      topics: [
        for (final chip in serviceRows(home['homeChips']))
          for (final part in [chip, ...serviceRows(chip['subChips'])])
            if (part['id'] case final String id
                when !_spoken.hasMatch(id) && _label(part['label']).isNotEmpty)
              (id: id, name: _label(part['label'])),
      ],
    );
    final sections = _map(_map(home['sectionContainer'])['sections']);
    for (final section in serviceRows(sections['items'])) {
      final about = _map(section['data']);
      if (_paidFor.hasMatch('${about['__typename']}')) continue;
      final title = _label(about['title']);
      final tiles = [
        for (final item in serviceRows(_map(section['sectionItems'])['items']))
          ?_tile(_map(item['content'])),
      ];
      if (tiles.isEmpty) continue;
      // The first without a name has the greeting over it.
      feed = feed.followedBy(
        ServiceFeed(
          shelves: [ServiceShelf(title: title, tiles: tiles)],
        ),
      );
    }
    final first = feed.shelves.indexWhere((shelf) => shelf.title.isEmpty);
    return ServiceFeed(
      shelves: [
        for (final (index, shelf) in feed.shelves.indexed)
          index == first
              ? ServiceShelf(title: greeting, tiles: shelf.tiles)
              : shelf,
      ],
      topics: feed.topics,
    );
  }

  Future<ServiceFeed> _recent(int from) async {
    final data = await _query('recents', {
      'uris': ['spotify:list:recents:page'],
      'offset': from,
      'limit': _pageSize,
    });
    final list = _map(serviceRows(data['lists']).firstOrNull?['items']);
    final rows = serviceRows(list['items']).toList();
    var feed = ServiceFeed.empty;
    for (final row in rows) {
      final entity = _map(row['entity']);
      final tile = _recentTile(entity);
      if (tile == null) continue;
      feed = feed.followedBy(
        ServiceFeed(
          shelves: [
            ServiceShelf(day: _day(row['addedAt']), tiles: [tile]),
          ],
        ),
      );
    }
    return ServiceFeed(
      shelves: feed.shelves,
      rest: _rest(list, from + rows.length, rows.isEmpty),
    );
  }

  Future<ServiceFeed> _releases(int from) async {
    final data = await _query('queryWhatsNewFeed', {
      'offset': from,
      'limit': _pageSize,
      'onlyUnPlayedItems': false,
      'includedContentTypes': ['ALBUM'],
      'includeEpisodeContentRatingsV2': true,
    });
    final list = _map(data['whatsNewFeedItems']);
    final rows = serviceRows(list['items']).toList();
    final tiles = [for (final row in rows) ?_tile(_map(row['content']))];
    return ServiceFeed(
      shelves: [if (tiles.isNotEmpty) ServiceShelf(tiles: tiles)],
      rest: _rest(list, from + rows.length, rows.isEmpty),
    );
  }

  Future<ServiceFeed> _most(String span) async {
    Map<String, Object?> range() => {
      'offset': 0,
      'limit': _pageSize,
      'sortBy': 'AFFINITY',
      'timeRange': span,
    };
    final data = await _query('userTopContent', {
      'includeTopArtists': true,
      'topArtistsInput': range(),
      'includeTopTracks': true,
      'topTracksInput': range(),
    });
    final profile = _map(_map(data['me'])['profile']);
    return ServiceFeed(
      topics: [for (final span in _spans) (id: span, name: '')],
      shelves: [
        for (final kind in const ['topArtists', 'topTracks'])
          if ([
                for (final row in serviceRows(_map(profile[kind])['items']))
                  ?_tile(row),
              ]
              case final tiles when tiles.isNotEmpty)
            ServiceShelf(tiles: tiles),
      ],
    );
  }

  /// Where the rest of [list] starts, of which all before [next] is read.
  static String? _rest(Map<String, dynamic> list, int next, bool ended) {
    if (ended) return null;
    final paging = _map(list['pagingInfo']);
    // It says so where it counts, and is null at the end.
    if (paging.containsKey('nextOffset')) {
      final said = paging['nextOffset'];
      return said is int && said >= next ? '$said' : null;
    }
    final total = list['totalCount'];
    return total is int && total > next ? '$next' : null;
  }

  // The things on a page

  static final _spoken = RegExp('podcast|audiobook|show', caseSensitive: false);

  /// Sections somebody paid Spotify for.
  static final _paidFor = RegExp('Promo|Sponsor|Advert|Ads?(?=[A-Z]|\$)');

  static final _address = RegExp(
    r'^spotify:(?:user:[^:]+:)?(track|album|playlist|artist):([0-9A-Za-z]+)$',
  );

  /// The songs marked as favourites, which have no address of a playlist.
  static final _liked = RegExp(
    r'^spotify:(?:collection:tracks|(?:user:[^:]+:)?collection)$',
  );

  /// What [uri] names, with the address Coda knows it by. Null for what is
  /// no music.
  static ({ServiceTileKind kind, String id})? _named(String uri) {
    if (_liked.hasMatch(uri)) {
      return (
        kind: ServiceTileKind.playlist,
        id: 'spotify:playlist:${SpotifyClient.likedId}',
      );
    }
    final match = _address.firstMatch(uri);
    if (match == null) return null;
    return (
      kind: switch (match[1]) {
        'track' => ServiceTileKind.song,
        'album' => ServiceTileKind.album,
        'artist' => ServiceTileKind.artist,
        _ => ServiceTileKind.playlist,
      },
      id: 'spotify:${match[1]}:${match[2]}',
    );
  }

  /// What [wrapper] holds, or null for a podcast, a book or something that is
  /// gone.
  static ServiceTile? _tile(Map<String, dynamic> wrapper) {
    final about = wrapper['data'] is Map<String, dynamic>
        ? _map(wrapper['data'])
        : wrapper;
    final uri = [
      about['uri'],
      wrapper['_uri'],
      wrapper['uri'],
    ].whereType<String>().firstOrNull;
    final named = uri == null ? null : _named(uri);
    final name = [
      _text(about['name']),
      _text(_map(about['profile'])['name']),
    ].firstWhere((name) => name.isNotEmpty, orElse: () => '');
    if (named == null || name.isEmpty) return null;
    final artists = [
      for (final list in const ['artists', 'firstArtist', 'otherArtists'])
        for (final artist in serviceRows(_map(about[list])['items']))
          _text(_map(artist['profile'])['name']),
    ].where((name) => name.isNotEmpty).toSet().join(', ');
    final album = _map(about['albumOfTrack']);
    final cover = _largest([
      _map(about['coverArt'])['sources'],
      _map(album['coverArt'])['sources'],
      _map(_map(about['visuals'])['avatarImage'])['sources'],
      for (final image in serviceRows(_map(about['images'])['items']))
        image['sources'],
    ]);
    if (named.kind == ServiceTileKind.song) {
      return ServiceTile.song(
        _song(
          named.id,
          name,
          artists,
          cover,
          album: _text(album['name']),
          millis:
              _map(about['duration'])['totalMilliseconds'] ??
              _map(about['trackDuration'])['totalMilliseconds'],
          explicit: _map(about['contentRating'])['label'] == 'EXPLICIT',
        ),
      );
    }
    return ServiceTile(
      kind: named.kind,
      id: named.id,
      name: name,
      about: switch (named.kind) {
        ServiceTileKind.album => artists,
        ServiceTileKind.playlist => [
          _plain(_text(about['description'])),
          _text(_map(_map(about['ownerV2'])['data'])['name']),
        ].firstWhere((text) => text.isNotEmpty, orElse: () => ''),
        _ => '',
      },
      cover: cover,
    );
  }

  /// The list of what was played describes everything the same way.
  static ServiceTile? _recentTile(Map<String, dynamic> entity) {
    final about = _map(entity['data']);
    final uri = about['uri'] ?? entity['_uri'];
    final named = uri is String ? _named(uri) : null;
    final identity = _map(about['identityTrait']);
    final name = _text(identity['name']);
    if (named == null || name.isEmpty) return null;
    final by = [
      for (final person in serviceRows(_map(identity['contributors'])['items']))
        _text(person['name']),
    ].where((name) => name.isNotEmpty).join(', ');
    final image = _map(
      _map(about['visualIdentityTrait'])['squareCoverImage'],
    )['image'];
    final cover = _largest([_map(_map(image)['data'])['sources']]);
    return named.kind == ServiceTileKind.song
        ? ServiceTile.song(_song(named.id, name, by, cover))
        : ServiceTile(
            kind: named.kind,
            id: named.id,
            name: name,
            about: named.kind == ServiceTileKind.artist ? '' : by,
            cover: cover,
          );
  }

  static Track _song(
    String uri,
    String name,
    String artists,
    String? cover, {
    String album = '',
    Object? millis,
    bool explicit = false,
  }) => Track(
    id: uri,
    name: name,
    artistName: artists,
    albumName: album,
    coverUrl: cover,
    duration: millis is num ? (millis / 1000).round() : 0,
    externalUrl: 'https://open.spotify.com/track/${uri.split(':').last}',
    explicit: explicit ? true : null,
  );

  static DateTime? _day(Object? date) => switch (date) {
    {'year': final int year, 'month': final int month, 'day': final int day} =>
      DateTime(year, month, day),
    _ => null,
  };

  static Map<String, dynamic> _map(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  /// A text Spotify has put into the person's language.
  static String _label(Object? value) => switch (value) {
    {'transformedLabel': final String label} => label.trim(),
    {'text': final String label} => label.trim(),
    _ => '',
  };

  /// [text] without the links that playlists have in theirs.
  static String _plain(String text) => text
      .replaceAll(RegExp('<[^>]*>'), '')
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp('&#(?:x27|39);'), "'")
      .replaceAll('&amp;', '&')
      .trim();

  /// The largest picture of the first list that has any.
  static String? _largest(List<Object?> lists) {
    for (final list in lists) {
      String? best;
      num widest = -1;
      for (final image in serviceRows(list)) {
        final url = image['url'];
        final width = image['width'] ?? image['maxWidth'];
        final wide = width is num ? width : 0;
        if (url is String && url.startsWith('https://') && wide > widest) {
          (best, widest) = (url, wide);
        }
      }
      if (best != null) return best;
    }
    return null;
  }

  /// The person's time zone by its distance alone, which is all the page
  /// needs for its greeting.
  static String _zone(Duration offset) {
    final hours = offset.inHours;
    // These names count the other way round.
    return hours == 0
        ? 'Etc/UTC'
        : 'Etc/GMT${hours > 0 ? '-' : '+'}${hours.abs()}';
  }

  // Asking

  Future<Map<String, dynamic>> _query(
    String name,
    Map<String, Object?> variables,
  ) async {
    for (var renewed = false; ; renewed = true) {
      final hash = _renewed[name] ?? _shipped[name]!;
      ServiceException? failure;
      try {
        final answer = ServiceHttp.json(
          await _client._ask(
            'POST',
            '/pathfinder/v2/query',
            host: _host,
            type: 'application/json;charset=UTF-8',
            headers: {
              'accept-language': PlatformDispatcher.instance.locale
                  .toLanguageTag(),
            },
            body: utf8.encode(
              jsonEncode({
                'variables': variables,
                'operationName': name,
                'extensions': {
                  'persistedQuery': {'version': 1, 'sha256Hash': hash},
                },
              }),
            ),
          ),
        );
        // A page that lacks one part still has the others.
        if (answer['data'] case final Map<String, dynamic> data) return data;
        if (!'${answer['errors']}'.toLowerCase().contains('persisted')) {
          throw const ServiceException(ServiceProblem.unexpected, 200);
        }
      } on ServiceException catch (error) {
        const unknown = {400, 404, 412};
        if (!unknown.contains(error.status)) rethrow;
        failure = error;
      }
      if (renewed || !await _renew(name, hash)) {
        throw failure ?? const ServiceException(ServiceProblem.unexpected, 200);
      }
    }
  }

  static final _script = RegExp(
    r'https://open\.spotifycdn\.com/cdn/build/web-player/'
    r'web-player\.[\w-]+\.js',
  );

  /// Reads what the web player calls its questions now. False when [name]
  /// still has the hash [old]. Anyone can read these pages, which are not
  /// told who asks.
  Future<bool> _renew(String name, String old) async {
    Future<String> read(Uri uri) async {
      final response = await _client._web.send(
        () => http.Request('GET', uri)
          // Others are sent a page without the player.
          ..headers['user-agent'] =
              'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36',
        attempts: 2,
      );
      return response.statusCode == 200
          ? utf8.decode(response.bodyBytes, allowMalformed: true)
          : '';
    }

    final page = await read(Uri.https('open.spotify.com', '/'));
    final script = _script.firstMatch(page)?.group(0);
    if (script == null) return false;
    _renewed.addAll(
      await compute(_questionsIn, (
        script: await read(Uri.parse(script)),
        names: _shipped.keys.toSet(),
      )),
    );
    return (_renewed[name] ?? old) != old;
  }

  static Map<String, String> _questionsIn(
    ({String script, Set<String> names}) of,
  ) => {
    for (final match in RegExp(
      r'\("(\w+)","query","([0-9a-f]{64})"',
    ).allMatches(of.script))
      if (of.names.contains(match[1])) match[1]!: match[2]!,
  };
}
