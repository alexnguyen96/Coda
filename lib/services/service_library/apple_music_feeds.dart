part of 'apple_music_client.dart';

/// Reads what Apple's documented interface tells of the person: what Apple
/// recommends to them, and what they played.
class _AppleMusicFeeds implements ServiceFeeds {
  const _AppleMusicFeeds(this._client);

  final AppleMusicClient _client;

  /// The most of what was played last, which Apple hands out ten at a time.
  static const _mostRecent = 30;

  @override
  Future<ServiceFeed> read(
    ServicePage page, {
    String? topic,
    String? rest,
  }) async => ServiceFeed(
    shelves: switch (page) {
      ServicePage.home => await _picked(),
      ServicePage.recent => [
        ..._shelf('', await _some('/me/recent/played', '10')),
        ..._shelf('', await _some('/me/recent/played/tracks', '30')),
      ],
      ServicePage.most => _shelf(
        '',
        await _some('/me/history/heavy-rotation', '10'),
      ),
      ServicePage.releases => const [],
    },
  );

  Future<List<Map<String, dynamic>>> _some(String path, String limit) async {
    final rows = <Map<String, dynamic>>[];
    await for (final page in _client._pages(
      _client._uri(path, {'limit': limit}),
    )) {
      rows.addAll(page.rows);
      if (rows.length >= _mostRecent) break;
    }
    return rows;
  }

  Future<List<ServiceShelf>> _picked() async {
    final answer = await _client._ask(
      'GET',
      _client._uri('/me/recommendations', {'limit': '30'}),
    );
    return [
      for (final row in serviceRows(answer?['data']))
        ..._shelf(switch (_attributes(row)['title']) {
          {'stringForDisplay': final String title} => title.trim(),
          _ => '',
        }, serviceRows(AppleMusicClient._relation(row, 'contents')?['data'])),
    ];
  }

  /// One shelf, or none when there is nothing in it that Coda can open.
  static List<ServiceShelf> _shelf(
    String title,
    Iterable<Map<String, dynamic>> rows,
  ) {
    final tiles = [for (final row in rows) ?_tile(row)];
    return [if (tiles.isNotEmpty) ServiceShelf(title: title, tiles: tiles)];
  }

  static ServiceTile? _tile(Map<String, dynamic> row) {
    final about = _attributes(row);
    final id = row['id'], name = _text(about['name']);
    if (id is! String || name.isEmpty) return null;
    final kind = switch (row['type']) {
      'songs' || 'library-songs' => ServiceTileKind.song,
      'albums' || 'library-albums' => ServiceTileKind.album,
      'playlists' || 'library-playlists' => ServiceTileKind.playlist,
      'artists' || 'library-artists' => ServiceTileKind.artist,
      // Stations play only in Apple's own apps.
      _ => null,
    };
    if (kind == null) return null;
    if (kind == ServiceTileKind.song) {
      final code = _text(about['isrc']);
      final song = _track(row, code.isEmpty ? null : code, null);
      return song == null ? null : ServiceTile.song(song);
    }
    return ServiceTile(
      kind: kind,
      id: '${LibraryService.appleMusic.scheme}:${kind.name}:$id',
      name: name,
      about: switch (kind) {
        ServiceTileKind.album => _text(about['artistName']),
        ServiceTileKind.playlist => _text(about['curatorName']),
        _ => '',
      },
      cover: _picture(about['artwork']),
    );
  }
}
