import 'package:mornye/models/lastfm_pick.dart';
import 'package:mornye/services/music_catalog.dart';
import 'package:mornye/services/scrobbling/listening_reader.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('ListeningShelves');

/// How much a shelf holds.
const lastfmShelfSize = 24;

/// Fills Home's listening shelves for one listener of ListenBrainz or
/// Last.fm.
///
/// Recommendations and new releases are made here: from the artists and
/// songs the service calls similar to what was heard most, and from the
/// release dates of the artists heard most. Songs a service picked itself
/// lead.
class ListeningShelves {
  ListeningShelves({
    required this.reader,
    required this.catalog,
    required this.user,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ListeningReader reader;
  final MusicCatalog catalog;
  final String user;
  final DateTime Function() _now;

  Future<List<LastfmPick>> load(LastfmShelf shelf) => switch (shelf) {
    LastfmShelf.artists => _artists(),
    LastfmShelf.albums => _albums(),
    LastfmShelf.songs => _songs(),
    LastfmShelf.releases => _releases(),
    LastfmShelf.recent => _recent(),
    LastfmShelf.blast => _blast(),
    LastfmShelf.topAlbums => _topAlbums(),
    LastfmShelf.topArtists => _topArtists(),
    LastfmShelf.topSongs => _topSongs(),
    LastfmShelf.charts => _charts(),
  };

  /// The first of [periods] with enough in it: a month for who listens
  /// daily, longer for who does not.
  Future<List<T>> _firstFull<T>(
    Future<List<T>> Function(ListeningPeriod period) read, {
    int enough = 6,
    List<ListeningPeriod> periods = const [
      ListeningPeriod.month,
      ListeningPeriod.halfYear,
      ListeningPeriod.overall,
    ],
  }) async {
    var most = <T>[];
    for (final period in periods) {
      final rows = await read(period);
      if (rows.length >= enough) return rows;
      if (rows.length > most.length) most = rows;
    }
    return most;
  }

  Future<List<ListeningArtist>> _favorites() => _firstFull(
    (period) => reader.topArtists(user, period: period),
    periods: const [ListeningPeriod.quarter, ListeningPeriod.overall],
  );

  /// Artists like the listener's favorites that they do not play yet, those
  /// close to several favorites first.
  Future<List<String>> _similar() async {
    final favorites = await _favorites();
    if (favorites.isEmpty) return const [];
    final known = {
      for (final artist in [
        ...favorites,
        ...await reader.topArtists(
          user,
          period: ListeningPeriod.overall,
          limit: 200,
        ),
      ])
        catalogName(artist.name),
    };
    final scores = <String, ({String name, double score})>{};
    final seeds = favorites.take(8).toList();
    for (final (rank, seed) in seeds.indexed) {
      final weight = 1 - rank / (seeds.length * 2);
      for (final row in await _kept(
        () => reader.similarArtists(seed.name),
        const <ListeningArtist>[],
      )) {
        final key = catalogName(row.name);
        if (known.contains(key)) continue;
        final before = scores[key]?.score ?? 0;
        scores[key] = (name: row.name, score: before + row.match * weight);
      }
    }
    final ranked = scores.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return [for (final row in ranked.take(lastfmShelfSize)) row.name];
  }

  Future<List<LastfmPick>> _artists() async =>
      _pictured([for (final name in await _similar()) (name: name, plays: 0)]);

  Future<List<LastfmPick>> _pictured(
    List<({String name, int plays})> artists,
  ) => Future.wait([
    for (final artist in artists)
      () async {
        final known = await _kept(() => catalog.artist(artist.name), null);
        return LastfmPick(
          kind: LastfmPickKind.artist,
          name: artist.name,
          image: known?.picture,
          plays: artist.plays,
        );
      }(),
  ]);

  Future<List<LastfmPick>> _albums() async {
    final artists = await _similar();
    final picks = await Future.wait([
      for (final artist in artists)
        () async {
          final albums = await _kept(
            () => reader.albumsOf(artist),
            const <ListeningAlbum>[],
          );
          return albums.isEmpty
              ? _kept(() => _bestKnown(artist), null)
              : _covered(albums.first, artist);
        }(),
    ]);
    return [for (final pick in picks) ?pick];
  }

  /// The album of [artist] most people of the catalog keep.
  Future<LastfmPick?> _bestKnown(String artist) async {
    final known = await catalog.artist(artist);
    if (known == null) return null;
    final releases = await catalog.releases(known.id);
    final albums = [
      for (final release in releases)
        if (release.kind == 'album') release,
    ];
    final best = (albums.isEmpty ? releases : albums).fold<CatalogRelease?>(
      null,
      (best, next) => best == null || next.fans > best.fans ? next : best,
    );
    return best == null
        ? null
        : LastfmPick(
            kind: LastfmPickKind.album,
            name: best.title,
            artist: known.name,
            image: best.cover,
            explicit: best.explicit,
          );
  }

  Future<LastfmPick> _covered(ListeningAlbum album, String artist) async {
    final by = album.artist.isEmpty ? artist : album.artist;
    return LastfmPick(
      kind: LastfmPickKind.album,
      name: album.name,
      artist: by,
      image:
          album.image ?? await _kept(() => catalog.cover(album.name, by), null),
      plays: album.plays,
    );
  }

  Future<List<LastfmPick>> _songs() async {
    final heard = [
      ...await reader.recentTracks(user),
      ...await _firstFull((period) => reader.topTracks(user, period: period)),
    ];
    final known = {for (final row in heard) _songKey(row.name, row.artist)};
    final artists = <String, int>{};
    final suggested = [
      for (final row in await _kept(
        () => reader.suggestedTracks(user),
        const <ListeningTrack>[],
      ))
        // No artist fills the shelf alone.
        if (!known.contains(_songKey(row.name, row.artist)) &&
            artists.update(
                  catalogName(row.artist),
                  (count) => count + 1,
                  ifAbsent: () => 1,
                ) <=
                2)
          row,
    ];
    if (suggested.length >= 6) return _songPicks(suggested);
    final seeds = <String, ListeningTrack>{};
    for (final row in heard) {
      // One song each of as many artists as there is room for.
      if (seeds.length < 10) {
        seeds.putIfAbsent(catalogName(row.artist), () => row);
      }
    }
    final lists = await Future.wait([
      for (final seed in seeds.values)
        _kept(
          () => reader.similarTracks(seed.name, seed.artist),
          const <ListeningTrack>[],
        ),
    ]);
    // One from each list in turn, so that no one song decides the shelf.
    final found = <String, ListeningTrack>{};
    for (var place = 0; place < 12; place++) {
      for (final list in lists) {
        if (place >= list.length) continue;
        final row = list[place];
        final key = _songKey(row.name, row.artist);
        if (!known.contains(key)) found.putIfAbsent(key, () => row);
      }
    }
    return _songPicks(found.values);
  }

  Future<List<LastfmPick>> _releases() async {
    final favorites = await _firstFull(
      (period) => reader.topArtists(user, period: period),
      enough: 20,
      periods: const [ListeningPeriod.halfYear, ListeningPeriod.overall],
    );
    final now = _now();
    final first = now.subtract(const Duration(days: 90));
    final last = now.add(const Duration(days: 60));
    final lists = await Future.wait([
      for (final artist in favorites.take(30))
        _kept(() async {
          final known = await catalog.artist(artist.name);
          if (known == null) return const <LastfmPick>[];
          return [
            for (final release in await catalog.releases(known.id))
              if (release.kind != 'compile' &&
                  release.date.isAfter(first) &&
                  release.date.isBefore(last))
                LastfmPick(
                  kind: LastfmPickKind.album,
                  name: release.title,
                  artist: known.name,
                  image: release.cover,
                  date: release.date,
                  explicit: release.explicit,
                ),
          ];
        }, const <LastfmPick>[]),
    ]);
    final found = <String, LastfmPick>{};
    for (final pick in lists.expand((list) => list)) {
      // A clean and an explicit edition, or a joint release of two favorites.
      found.putIfAbsent(catalogName(pick.name), () => pick);
    }
    return (found.values.toList()..sort((a, b) => b.date!.compareTo(a.date!)))
        .take(lastfmShelfSize + 6)
        .toList();
  }

  Future<List<LastfmPick>> _recent() async =>
      _albumsHeard(await reader.recentTracks(user));

  /// The albums heard, each once, in the order of [rows].
  List<LastfmPick> _albumsHeard(
    List<ListeningTrack> rows, {
    int yearsAgo = 0,
    int limit = lastfmShelfSize,
  }) {
    final found = <String, LastfmPick>{};
    for (final row in rows) {
      if (row.album.isEmpty) continue;
      found.putIfAbsent(
        '${catalogName(row.album)}\n${catalogName(row.artist)}',
        () => LastfmPick(
          kind: LastfmPickKind.album,
          name: row.album,
          artist: row.artist,
          image: row.image,
          yearsAgo: yearsAgo,
        ),
      );
    }
    return found.values.take(limit).toList();
  }

  /// What played around this day in the years before, the most heard of each
  /// week first.
  Future<List<LastfmPick>> _blast() async {
    final now = _now();
    final weeks = await Future.wait([
      for (var years = 1; years <= 8; years++)
        _kept(() async {
          final day = DateTime(now.year - years, now.month, now.day);
          final rows = await reader.recentTracks(
            user,
            from: day.subtract(const Duration(days: 4)),
            to: day.add(const Duration(days: 4)),
          );
          final counts = <String, int>{};
          for (final row in rows) {
            final key = _songKey(row.album, row.artist);
            counts[key] = (counts[key] ?? 0) + 1;
          }
          int heard(LastfmPick pick) =>
              counts[_songKey(pick.name, pick.artist)] ?? 0;
          final albums = _albumsHeard(rows, yearsAgo: years, limit: 200)
            ..sort((a, b) => heard(b).compareTo(heard(a)));
          return albums.take(6).toList();
        }, const <LastfmPick>[]),
    ]);
    // An album heard every year stands at the year closest to now.
    final found = <String, LastfmPick>{};
    for (final pick in weeks.expand((week) => week)) {
      found.putIfAbsent(_songKey(pick.name, pick.artist), () => pick);
    }
    return found.values.take(lastfmShelfSize).toList();
  }

  Future<List<LastfmPick>> _topAlbums() async {
    final albums = await _firstFull(
      (period) => reader.topAlbums(user, period: period),
    );
    return Future.wait([
      for (final album in albums.take(lastfmShelfSize))
        _covered(album, album.artist),
    ]);
  }

  Future<List<LastfmPick>> _topArtists() async {
    final artists = await _firstFull(
      (period) => reader.topArtists(user, period: period),
    );
    return _pictured([
      for (final artist in artists.take(lastfmShelfSize))
        (name: artist.name, plays: artist.plays),
    ]);
  }

  Future<List<LastfmPick>> _topSongs() async => _songPicks(
    await _firstFull((period) => reader.topTracks(user, period: period)),
  );

  Future<List<LastfmPick>> _charts() async =>
      _songPicks(await reader.chartTracks());

  Future<List<LastfmPick>> _songPicks(Iterable<ListeningTrack> rows) =>
      Future.wait([
        for (final row in rows.take(lastfmShelfSize))
          () async {
            final known = await _kept(
              () => catalog.song(row.name, row.artist),
              null,
            );
            return LastfmPick(
              kind: LastfmPickKind.song,
              name: row.name,
              artist: row.artist,
              album: row.album.isEmpty ? known?.album ?? '' : row.album,
              image: row.image ?? known?.cover,
              plays: row.plays,
              catalogId: known?.id,
              isrc: known?.isrc,
              preview: known?.preview,
              seconds: known?.seconds ?? 0,
              explicit: known?.explicit ?? false,
            );
          }(),
      ]);

  /// One artist or song that cannot be looked up leaves the rest standing.
  Future<T> _kept<T>(Future<T> Function() read, T otherwise) async {
    try {
      return await read();
    } on Object catch (error) {
      _log.w('A lookup for Home failed: ${error.runtimeType}');
      return otherwise;
    }
  }
}

String _songKey(String name, String artist) =>
    '${catalogName(name)}\n${catalogName(artist)}';
