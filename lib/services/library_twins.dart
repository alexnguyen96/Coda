import 'package:mornye/models/library_collections.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';

final _parted = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _featured = RegExp(
  r'\s*[(\[]\s*(?:feat|ft|featuring|with)\b[^)\]]*[)\]]',
  caseSensitive: false,
);

/// One service ends the names of short records with what they are.
final _format = RegExp(r'\s+-\s+(?:single|ep)$', caseSensitive: false);
final _filler = RegExp(r'\b(?:edition|version)\b');
final _nextArtist = RegExp(
  r'\s*(?:,|&|/|;|\band\b|\bfeat\b\.?|\bft\b\.?|\bfeaturing\b|\bwith\b|\bx\b)\s*',
  caseSensitive: false,
);

String _words(String text) {
  final low = text.trim().toLowerCase();
  final words = low.replaceAll(_parted, ' ').trim();
  // A name can be one sign only.
  return words.isEmpty ? low : words;
}

/// The same for one artist at every service.
String artistMatchKey(String name) => _words(name);

/// The same for one playlist at every service.
String playlistMatchKey(String name) => _words(name);

/// The same for one album at every service. Two albums can share it, as those
/// an artist named after themselves; [sameAlbum] tells them apart.
String albumMatchKey(String name, String artist) {
  final title = _words(
    name.replaceAll(_featured, '').replaceAll(_format, ''),
  ).replaceAll(_filler, '').replaceAll(_parted, ' ').trim();
  // Services join the names of several artists in their own ways.
  final first = artist.split(_nextArtist).first;
  return '${title.isEmpty ? _words(name) : title}|'
      '${_words(first.isEmpty ? artist : first)}';
}

/// What tells two albums of one name apart.
typedef AlbumFacts = ({String year, List<Track> tracks});

/// Whether two albums with the same [albumMatchKey] are one, by their songs
/// where both are known, else by the years they came out in.
bool sameAlbum(AlbumFacts a, AlbumFacts b) {
  if (a.tracks.isNotEmpty && b.tracks.isNotEmpty) {
    Set<String> titles(AlbumFacts album) => {
      for (final track in album.tracks)
        _words(track.name.replaceAll(_featured, '')),
    };
    final (first, second) = (titles(a), titles(b));
    final least = first.length < second.length ? first.length : second.length;
    return first.intersection(second).length * 2 >= least;
  }
  final (first, second) = (int.tryParse(a.year), int.tryParse(b.year));
  return first == null || second == null || (first - second).abs() <= 1;
}

/// The items of the later [lists] that an earlier one has as well. Each item
/// of a list stands for one of another at most.
Set<T> repeatedItems<T extends Object>(
  Iterable<Iterable<T>> lists, {
  required String Function(T item) keyOf,
  bool Function(T a, T b)? same,
}) {
  final repeated = <T>{};
  final kept = <String, List<T>>{};
  for (final list in lists) {
    final fresh = <(String, T)>[];
    final taken = <T>{};
    for (final item in list) {
      final key = keyOf(item);
      final twin = kept[key]
          ?.where(
            (other) =>
                !taken.contains(other) && (same == null || same(other, item)),
          )
          .firstOrNull;
      if (twin == null) {
        fresh.add((key, item));
      } else {
        taken.add(twin);
        repeated.add(item);
      }
    }
    for (final (key, item) in fresh) {
      (kept[key] ??= []).add(item);
    }
  }
  return repeated;
}

/// One playlist as the services have it: the Library's playlist that follows
/// each, by its id.
typedef PlaylistTwins = Map<LibraryService, String>;

/// How many songs of the smaller playlist the other has too, from 0 to 1, by
/// the codes the recordings carry. Null when too few of them have one.
double? _shared(UserPlaylistCollection a, UserPlaylistCollection b) {
  Set<String> codes(UserPlaylistCollection playlist) => {
    for (final key in playlist.trackKeys)
      if (key.startsWith('isrc:')) key,
  };
  final (first, second) = (codes(a), codes(b));
  if (first.length * 2 < a.trackCount || second.length * 2 < b.trackCount) {
    return null;
  }
  final least = first.length < second.length ? first.length : second.length;
  return least < 3 ? null : first.intersection(second).length / least;
}

/// How alike two playlists of one name are, or null when they are not the
/// same. A copy at another service misses some songs and has others in
/// another recording.
double? _likeness(UserPlaylistCollection a, UserPlaylistCollection b) {
  if (a.trackCount == 0 || b.trackCount == 0) return 0;
  if (_shared(a, b) case final shared?) return shared < 0.3 ? null : shared;
  final (few, many) = a.trackCount < b.trackCount
      ? (a.trackCount, b.trackCount)
      : (b.trackCount, a.trackCount);
  return few * 2 < many ? null : few / many / 2;
}

/// The playlists that more than one service has, among the Library's
/// [playlists]. The person's own never count, even with the same name.
List<PlaylistTwins> playlistTwins(Iterable<UserPlaylistCollection> playlists) {
  final named = <String, Map<LibraryService, List<UserPlaylistCollection>>>{};
  for (final playlist in playlists) {
    final service = LibraryService.ofPlaylist(playlist.id);
    if (service == null) continue;
    final group = named[playlistMatchKey(playlist.name)] ??= {};
    (group[service] ??= []).add(playlist);
  }
  final twins = <PlaylistTwins>[];
  for (final group in named.values) {
    if (group.length < 2) continue;
    final [first, ...others] = LibraryService.preferred
        .where(group.containsKey)
        .toList();
    final found = [
      for (final playlist in group[first]!) {first: playlist},
    ];
    for (final service in others) {
      // The closest pairs first, as a service can have a name twice.
      final pairs = [
        for (final row in found)
          for (final playlist in group[service]!)
            if (_likeness(row.values.first, playlist) case final likeness?)
              (likeness, row, playlist),
      ]..sort((a, b) => b.$1.compareTo(a.$1));
      final used = <String>{};
      for (final (_, row, playlist) in pairs) {
        if (!row.containsKey(service) && used.add(playlist.id)) {
          row[service] = playlist;
        }
      }
      for (final playlist in group[service]!) {
        if (!used.contains(playlist.id)) found.add({service: playlist});
      }
    }
    for (final row in found) {
      if (row.length > 1) {
        twins.add({
          for (final MapEntry(:key, :value) in row.entries) key: value.id,
        });
      }
    }
  }
  return twins;
}
