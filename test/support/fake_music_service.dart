import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_writer.dart';

/// A song of the world, which the services call by names of their own.
Track worldSong(
  String name, {
  String artist = 'Ann',
  String album = 'Blue',
  int length = 100,
  bool code = true,
}) => Track(
  id: name,
  name: name,
  artistName: artist,
  albumName: album,
  duration: length,
  isrc: code
      ? 'US${name.hashCode.abs().toString().padLeft(10, '0')}'.substring(0, 12)
      : null,
);

/// A music service that keeps one library, and sells the songs, albums and
/// artists a test names.
class FakeMusicService implements ServiceClient, ServiceWriter {
  FakeMusicService(this.service);

  final LibraryService service;

  /// What it sells, by the names the world knows.
  final songs = <String, Track>{};
  final catalog = <String, AlbumOffer>{};
  final people = <String>{};

  final marked = <Track>[];
  final kept = <ServiceAlbum>[];
  final followed = <ServiceArtist>[];
  final lists =
      <
        String,
        ({String name, List<Track> songs, bool editable, String? revision})
      >{};

  /// What was asked of it, to change something.
  final log = <String>[];
  final looked = <String>[];

  /// Fails the request whose name contains it, that many times.
  final failing = <String, int>{};
  ServiceProblem problem = ServiceProblem.unexpected;

  /// Does what it is asked to and then loses the answer.
  String? loses;
  int reads = 0;

  void sells(Iterable<Track> tracks) {
    for (final track in tracks) {
      songs[track.name] = own(track);
    }
  }

  String idOf(String name) => switch (service) {
    LibraryService.spotify => 'spotify:track:$name',
    LibraryService.appleMusic => 'apple-music:$name',
    LibraryService.youtubeMusic => name,
  };

  Track own(Track track) => track.copyWith(id: idOf(track.name));

  /// The name for its own requests, without Coda's scheme.
  String _bare(String id) =>
      service == LibraryService.appleMusic ? id.split(':').last : id;

  void _may(String request) {
    for (final MapEntry(:key, :value) in failing.entries) {
      if (request.contains(key) && value > 0) {
        failing[key] = value - 1;
        throw ServiceException(problem);
      }
    }
  }

  void _lose(String request) {
    if (loses != null && request.contains(loses!)) {
      loses = null;
      throw const ServiceException(ServiceProblem.offline);
    }
  }

  Iterable<Track> _named(List<String> ids) =>
      ids.map((id) => songs[id.split(':').last]!);

  ServiceLibrary get library => ServiceLibrary(
    syncedAt: DateTime(2100),
    playlists: [
      for (final MapEntry(:key, :value) in lists.entries)
        ServicePlaylist(
          id: key,
          name: value.name,
          count: value.songs.length,
          editable: value.editable,
          revision: value.revision,
        ),
    ],
    albums: kept,
    artists: followed,
  );

  void list(
    String id,
    List<Track> songs, {
    String? name,
    bool editable = true,
    String? revision,
  }) => lists[id] = (
    name: name ?? id,
    songs: [for (final song in songs) own(song)],
    editable: editable,
    revision: revision,
  );

  List<String> namesIn(String id) => [
    for (final song in lists[id]!.songs) song.name,
  ];

  @override
  ServiceWriter get writer => this;

  @override
  int get sideBySide => 1;

  @override
  Future<String> account() async => 'Ann';

  @override
  Future<List<ServicePlaylist>> playlists() async => library.playlists;

  @override
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist) async {
    reads++;
    _may('read ${playlist.id}');
    return [...lists[playlist.id]!.songs];
  }

  @override
  Stream<ServicePart<ServiceAlbum>> albums() async* {}

  @override
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums) async =>
      albums;

  @override
  Stream<ServicePart<ServiceArtist>> artists() async* {}

  @override
  Future<List<String?>> find(List<Track> tracks) async {
    _may('find');
    looked.addAll(tracks.map((track) => track.name));
    return [
      for (final track in tracks)
        songs.containsKey(track.name) ? _bare(idOf(track.name)) : null,
    ];
  }

  @override
  Future<void> createPlaylist(String name, List<String> songs) async =>
      addSongs(await makePlaylist(name), songs);

  @override
  Future<List<Track>> favorites() async {
    reads++;
    return [...marked];
  }

  @override
  Future<void> addFavorites(List<String> songs) async {
    _may('mark');
    for (final song in _named(songs)) {
      marked.insert(0, song);
    }
    log.add('mark ${songs.map((id) => id.split(':').last).join(' ')}');
    _lose('mark');
  }

  @override
  Future<AlbumOffer?> findAlbum(ServiceAlbum album) async {
    looked.add(album.name);
    return catalog[album.name];
  }

  @override
  Future<void> addAlbums(List<String> albums) async {
    _may('albums');
    log.add('albums ${albums.join(' ')}');
  }

  @override
  Future<String?> findArtist(String name, {Track? song}) async =>
      people.contains(name) ? '$name/${song?.name}' : null;

  @override
  Future<void> addArtists(List<String> artists) async =>
      log.add('artists ${artists.join(' ')}');

  @override
  Future<String> makePlaylist(String name) async {
    _may('make $name');
    final id = 'made-${lists.length}';
    lists[id] = (name: name, songs: [], editable: true, revision: null);
    log.add('make $name');
    _lose('make');
    return id;
  }

  @override
  Future<void> addSongs(String playlist, List<String> songs) async {
    _may('add $playlist');
    lists[playlist]!.songs.addAll(_named(songs));
    log.add('add ${songs.map((id) => id.split(':').last).join(' ')}');
    _lose('add');
  }

  @override
  void close() {}
}
