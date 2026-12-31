import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';

/// What of an answer of YouTube Music's website is read here. It describes
/// pages, not things: a song is a row whose columns only show by their links
/// and their look what they are.
typedef PagePart = Map<String, dynamic>;

/// Everything called [name] in [page], from top to bottom.
List<PagePart> partsCalled(String name, Object? page) {
  final found = <PagePart>[];
  void look(Object? value) {
    if (value is List) return value.forEach(look);
    if (value is! PagePart) return;
    for (final MapEntry(:key, value: inner) in value.entries) {
      if (key == name && inner is PagePart) {
        found.add(inner);
      } else {
        look(inner);
      }
    }
  }

  look(page);
  return found;
}

/// The first thing called [name] in [page].
PagePart? partCalled(String name, Object? page) =>
    partsCalled(name, page).firstOrNull;

/// What is at the end of [path] in [node], if it is a [T].
T? partAt<T>(Object? node, List<String> path) {
  var here = node;
  for (final name in path) {
    if (here is! PagePart) return null;
    here = here[name];
  }
  return here is T ? here : null;
}

Iterable<PagePart> _runs(Object? text) =>
    (partAt<List<Object?>>(text, const ['runs']) ?? const [])
        .whereType<PagePart>();

/// The words of a text node.
String pageText(Object? text) =>
    _runs(text).map((run) => '${run['text'] ?? ''}').join().trim();

/// The runs of [text] between the dots, as in "Album • Ann • 2020".
List<List<PagePart>> _groups(Object? text) {
  final groups = [<PagePart>[]];
  for (final run in _runs(text)) {
    if ('${run['text']}'.trim() == '\u2022') {
      groups.add([]);
    } else {
      groups.last.add(run);
    }
  }
  return [
    for (final group in groups)
      if (group.isNotEmpty) group,
  ];
}

String _words(List<PagePart> group) =>
    group.map((run) => '${run['text'] ?? ''}').join().trim();

/// A page something leads to, and what kind of page it is.
({String id, String kind})? _pageOf(Object? node) {
  final page = partAt<PagePart>(node, const [
    'navigationEndpoint',
    'browseEndpoint',
  ]);
  if (page?['browseId'] case final String id) {
    return (
      id: id,
      kind:
          partAt<String>(page, const [
            'browseEndpointContextSupportedConfigs',
            'browseEndpointContextMusicConfig',
            'pageType',
          ]) ??
          '',
    );
  }
  return null;
}

bool _isArtist(({String id, String kind})? page) =>
    page != null &&
    (page.kind.contains('ARTIST') || page.kind.contains('USER_CHANNEL'));

bool _isAlbum(({String id, String kind})? page) =>
    page != null && page.id.startsWith('MPREb');

final _sizes = RegExp(r'=w(\d+)-h(\d+)|=s\d+(?=-|$)');

/// The largest picture in [node]. Square ones come in the size a cover is
/// shown in.
String? pagePicture(Object? node) {
  String? url;
  num widest = -1;
  void look(Object? value) {
    if (value is List) return value.forEach(look);
    if (value is! PagePart) return;
    if (value case {'url': final String address}) {
      final width = switch (value['width']) {
        final num width => width,
        _ => 0,
      };
      if (width > widest) (url, widest) = (address, width);
    }
    value.values.forEach(look);
  }

  look(
    partAt<Object>(node, const ['musicThumbnailRenderer', 'thumbnail']) ?? node,
  );
  final found = url;
  if (found == null || !found.startsWith(RegExp('https?:|//'))) return null;
  final whole = found.startsWith('//') ? 'https:$found' : found;
  final host = Uri.tryParse(whole)?.host ?? '';
  if (!host.endsWith('googleusercontent.com') && !host.endsWith('ggpht.com')) {
    // What follows makes a still of a video smaller.
    return whole.split('?sqp=').first;
  }
  return whole.replaceFirstMapped(
    _sizes,
    (size) => size[1] == null
        ? '=s544'
        : size[1] == size[2]
        ? '=w544-h544'
        : size[0]!,
  );
}

final _clock = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})$');

/// The seconds in "3:05" or "1:02:03", or null for another text.
int? _seconds(String text) => switch (_clock.firstMatch(text)) {
  final match? =>
    int.parse(match[1] ?? '0') * 3600 +
        int.parse(match[2]!) * 60 +
        int.parse(match[3]!),
  null => null,
};

final _year = RegExp(r'^\d{4}$');
final _count = RegExp(r'([\d.,]+)\s+(?:song|track)', caseSensitive: false);

/// How many songs "50 songs • 3 hours" speaks of; 0 when it does not.
int _songsIn(String text) => switch (_count.firstMatch(text)) {
  final match? => int.tryParse(match[1]!.replaceAll(RegExp('[.,]'), '')) ?? 0,
  null => 0,
};

/// Says what a row is about, or how often it was heard, and never who made
/// it.
final _noArtist = RegExp(
  r'^(?:song|video|album|single|ep|artist|(?:auto )?playlist|profile)$|'
  r'^[\d.,]+[KMB]? (?:plays?|views?|subscribers?|likes?|songs?|tracks?)$|'
  r'^\d+ (?:hours?|min(?:ute)?s?|days?|weeks?|months?|years?)\b',
  caseSensitive: false,
);
final _joiner = RegExp(r'^(?:,|&|and|x|\+|/)$', caseSensitive: false);

/// Who made the thing [groups] describe, and the page of the first of them.
({String names, String? id}) _artists(Iterable<List<PagePart>> groups) {
  for (final group in groups) {
    if (!group.any((run) => _isArtist(_pageOf(run)))) continue;
    return (
      names: [
        for (final run in group)
          if ('${run['text']}'.trim() case final name
              when name.isNotEmpty && !_joiner.hasMatch(name))
            name,
      ].join(', '),
      id: group.map(_pageOf).where(_isArtist).first!.id,
    );
  }
  // Artists without a page of their own are plain text.
  for (final group in groups) {
    final text = _words(group);
    if (text.isEmpty ||
        _noArtist.hasMatch(text) ||
        _seconds(text) != null ||
        _year.hasMatch(text) ||
        group.any((run) => _pageOf(run) != null)) {
      continue;
    }
    return (names: text.replaceAll(RegExp(r'\s+&\s+'), ', '), id: null);
  }
  return (names: '', id: null);
}

/// A song of a list.
typedef PageSong = ({
  Track track,

  /// Whether this is its video, which an album page may name in its place.
  bool isVideo,
});

final _songId = RegExp(r'^[\w-]{11}$');

bool isYouTubeSongId(String id) => _songId.hasMatch(id);

List<Object?> _columns(PagePart row, String list, String name) => [
  for (final column in (row[list] as List?) ?? const [])
    partAt<Object>(column, [name, 'text']),
];

/// The song of [row]; null for one that cannot be played or is none.
PageSong? pageSong(PagePart row) {
  final columns = _columns(
    row,
    'flexColumns',
    'musicResponsiveListItemFlexColumnRenderer',
  );
  if (columns.isEmpty) return null;
  final title = columns.first;
  final watch =
      partCalled('watchEndpoint', [_runs(title).toList()]) ??
      partCalled('watchEndpoint', row['overlay']);
  final id =
      partAt<String>(row, const ['playlistItemData', 'videoId']) ??
      watch?['videoId'];
  final name = pageText(title);
  final kind = partCalled('watchEndpointMusicConfig', watch)?['musicVideoType'];
  if (id is! String ||
      !isYouTubeSongId(id) ||
      name.isEmpty ||
      '$kind'.contains('PODCAST') ||
      '${row['musicItemRendererDisplayPolicy']}'.contains('GREY_OUT')) {
    return null;
  }
  final groups = [for (final column in columns.skip(1)) ..._groups(column)];
  final fixed = _columns(
    row,
    'fixedColumns',
    'musicResponsiveListItemFixedColumnRenderer',
  );
  final artists = _artists(groups);
  final album = [
    for (final group in groups)
      for (final run in group)
        if (_pageOf(run) case final page? when _isAlbum(page))
          (id: page.id, name: '${run['text']}'.trim()),
  ].firstOrNull;
  return (
    track: Track(
      id: id,
      source: LibraryService.youtubeMusic.scheme,
      name: name,
      artistName: artists.names,
      artistId: artists.id,
      albumName: album?.name ?? '',
      albumId: album?.id,
      coverUrl: pagePicture(row['thumbnail']),
      duration:
          [
            for (final text in [...fixed.map(pageText), ...groups.map(_words)])
              ?_seconds(text),
          ].firstOrNull ??
          0,
      trackNumber: int.tryParse(pageText(row['index'])),
      externalUrl: 'https://music.youtube.com/watch?v=$id',
      explicit: '${row['badges']}'.contains('EXPLICIT') ? true : null,
    ),
    isVideo: kind != null && kind != 'MUSIC_VIDEO_TYPE_ATV',
  );
}

/// The songs in [part] of a page, in order.
List<PageSong> pageSongs(Object? part) => [
  for (final row in partsCalled('musicResponsiveListItemRenderer', part))
    ?pageSong(row),
];

/// The song or video a tile plays; null for a tile of something else.
Track? pageTileSong(PagePart tile) {
  final watch = partAt<PagePart>(tile, const [
    'navigationEndpoint',
    'watchEndpoint',
  ]);
  final id = watch?['videoId'], name = pageText(tile['title']);
  if (id is! String || !isYouTubeSongId(id) || name.isEmpty) return null;
  final kind = partCalled('watchEndpointMusicConfig', watch)?['musicVideoType'];
  if ('$kind'.contains('PODCAST')) return null;
  final artists = _artists(_groups(tile['subtitle']));
  return Track(
    id: id,
    source: LibraryService.youtubeMusic.scheme,
    name: name,
    artistName: artists.names,
    artistId: artists.id,
    albumName: '',
    coverUrl: pagePicture(tile['thumbnailRenderer']),
    duration: 0,
    externalUrl: 'https://music.youtube.com/watch?v=$id',
    explicit: '${tile['subtitleBadges']}'.contains('EXPLICIT') ? true : null,
  );
}

/// The shelves of [page], each with its name and the parts in it.
List<({String title, List<PagePart> parts})> pageShelves(Object? page) => [
  for (final (shelf, title) in [
    for (final shelf in partsCalled('musicCarouselShelfRenderer', page))
      (
        shelf,
        partCalled('musicCarouselShelfBasicHeaderRenderer', shelf)?['title'],
      ),
    for (final shelf in partsCalled('musicShelfRenderer', page))
      (shelf, shelf['title']),
  ])
    (
      title: pageText(title),
      parts: [...((shelf['contents'] as List?) ?? const []).whereType()],
    ),
];

/// An album, an artist or a playlist, as a tile or a row of a page.
class PageEntry {
  PageEntry._({
    required this.id,
    required this.kind,
    required this.name,
    required this.picture,
    required List<List<PagePart>> about,
    required this.menu,
  }) : _about = about;

  /// Null for what leads to no page.
  static PageEntry? _of(PagePart node, Object? title, Object? about) {
    final page = _pageOf(node), name = pageText(title);
    if (page == null || name.isEmpty) return null;
    return PageEntry._(
      id: page.id,
      kind: page.kind,
      name: name,
      picture: pagePicture(node['thumbnailRenderer'] ?? node['thumbnail']),
      about: _groups(about),
      menu: node['menu'],
    );
  }

  /// All in [part] of a page. A library is shown in tiles or in rows, as the
  /// person last chose.
  static List<PageEntry> all(Object? part) => [
    for (final tile in partsCalled('musicTwoRowItemRenderer', part))
      ?_of(tile, tile['title'], tile['subtitle']),
    for (final row in partsCalled('musicResponsiveListItemRenderer', part))
      if (_columns(
            row,
            'flexColumns',
            'musicResponsiveListItemFlexColumnRenderer',
          )
          case [final title, ...final others])
        ?_of(row, title, others.firstOrNull),
  ];

  final String id;
  final String kind;
  final String name;
  final String? picture;
  final List<List<PagePart>> _about;
  final Object? menu;

  bool get isAlbum => id.startsWith('MPREb');

  bool get isArtist => _isArtist((id: id, kind: kind));

  bool get isPlaylist => id.startsWith('VL');

  ({String names, String? id}) get artists => _artists(_about);

  String get year =>
      _about.map(_words).firstWhere(_year.hasMatch, orElse: () => '');

  int get songs => _songsIn(_about.map(_words).join(' '));

  /// Who made a playlist, which has no other mark than its place.
  String get owner => _about
      .map(_words)
      .firstWhere((text) => !_noArtist.hasMatch(text), orElse: () => '');

  /// The list behind an album, which goes by it when it is saved.
  String? get list => [
    for (final part in [
      ...partsCalled('watchPlaylistEndpoint', menu),
      ...partsCalled('target', menu),
    ])
      if (part['playlistId'] case final String id when id.startsWith('OLAK'))
        id,
  ].firstOrNull;

  /// Whether the menu lets the person change it.
  bool get isEditable =>
      partCalled('playlistEditorEndpoint', menu) != null ||
      partCalled('deletePlaylistEndpoint', menu) != null;
}

/// What stands above the songs of an album or a playlist.
class PageHeader {
  const PageHeader._(this._node);

  static const _names = [
    'musicResponsiveHeaderRenderer',
    'musicDetailHeaderRenderer',
  ];

  /// The part of [page] it is read from, for [of] to find again.
  static PagePart? nodeOf(Object? page) {
    for (final name in _names) {
      if (partCalled(name, page) case final node?) return {name: node};
    }
    return null;
  }

  static PageHeader? of(Object? page) => switch (nodeOf(page)) {
    final node? => PageHeader._(node.values.first as PagePart),
    null => null,
  };

  final PagePart _node;

  String get name => pageText(_node['title']);

  /// How many songs it says there are; 0 when it does not tell.
  int get songs => _songsIn(pageText(_node['secondSubtitle']));
}

/// What leads to the rest of a list, or null at its end.
String? pageRest(Object? part) {
  final old = partCalled('nextContinuationData', part)?['continuation'];
  if (old is String && old.isNotEmpty) return old;
  final token = partCalled(
    'continuationCommand',
    partsCalled('continuationItemRenderer', part),
  )?['token'];
  return token is String && token.isNotEmpty ? token : null;
}
