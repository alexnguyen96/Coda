part of 'youtube_music_client.dart';

/// Reads the pages YouTube Music's website makes for the person.
class _YouTubeMusicFeeds implements ServiceFeeds {
  const _YouTubeMusicFeeds(this._client);

  final YouTubeMusicClient _client;

  @override
  Future<ServiceFeed> read(
    ServicePage page, {
    String? topic,
    String? rest,
  }) async {
    final Object? answer;
    if (rest != null) {
      answer = (await _client._more(rest))?['continuationContents'];
      if (answer == null) {
        throw const ServiceException(ServiceProblem.unexpected);
      }
    } else {
      answer = await _client._do('browse', {
        'browseId': page == ServicePage.home
            ? 'FEmusic_home'
            : 'FEmusic_history',
        'params': ?topic,
      });
    }
    final list =
        partCalled('sectionListRenderer', answer) ??
        partCalled('sectionListContinuation', answer);
    return ServiceFeed(
      shelves: [
        for (final shelf in pageShelves(list?['contents']))
          if ([for (final part in shelf.parts) ?_tile(part)] case final tiles
              when tiles.isNotEmpty)
            ServiceShelf(title: shelf.title, tiles: tiles),
      ],
      topics: [
        for (final chip in partsCalled('chipCloudChipRenderer', list))
          if (partAt<String>(chip, const [
                'navigationEndpoint',
                'browseEndpoint',
                'params',
              ])
              case final id?
              when !_spokenTopic.hasMatch(pageText(chip['text'])))
            (id: id, name: pageText(chip['text'])),
      ],
      // The shelves have marks of their own.
      rest: pageRest({'continuations': list?['continuations']}),
    );
  }

  /// The pages are asked for in English.
  static final _spokenTopic = RegExp('podcast', caseSensitive: false);

  static ServiceTile? _tile(PagePart part) {
    final song = switch (part) {
      {'musicResponsiveListItemRenderer': final PagePart row} => pageSong(
        row,
      )?.track,
      {'musicTwoRowItemRenderer': final PagePart tile} => pageTileSong(tile),
      _ => null,
    };
    if (song != null) return ServiceTile.song(song);
    final entry = PageEntry.all(part).firstOrNull;
    if (entry == null) return null;
    final (kind, id, about) = switch (entry) {
      _ when entry.isAlbum => (
        ServiceTileKind.album,
        entry.id,
        entry.artists.names,
      ),
      _ when entry.isArtist => (
        ServiceTileKind.artist,
        entry.id.replaceFirst('MPLA', ''),
        '',
      ),
      _
          when entry.isPlaylist &&
              !YouTubeMusicClient._spoken.hasMatch(entry.id) =>
        (ServiceTileKind.playlist, entry.id.substring(2), entry.owner),
      _ => (null, '', ''),
    };
    if (kind == null) return null;
    return ServiceTile(
      kind: kind,
      id: '${LibraryService.youtubeMusic.scheme}:${kind.name}:$id',
      name: entry.name,
      about: about,
      cover: entry.picture,
    );
  }
}
