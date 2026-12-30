part of 'spotify_library_client.dart';

/// A recording of a song, as Spotify's apps play it.
@immutable
class SpotifyRecording {
  const SpotifyRecording({
    required this.id,
    required this.duration,
    required this.files,
  });

  /// The 16 bytes of its id, in hex.
  final String id;
  final Duration duration;

  /// The file of each bit rate in kb/s, all Ogg Vorbis.
  final Map<int, String> files;
}

/// Finds the sound of songs. Spotify documents none of it either: the
/// messages are those of librespot.
extension SpotifySongFiles on SpotifyLibraryClient {
  static const _rates = {0: 96, 1: 160, 2: 320};

  /// The recordings that play for the song at [uri], the first to be tried
  /// first. None when Spotify does not have it any more.
  Future<List<SpotifyRecording>> recordings(String uri) async {
    final song = (await _about(_Kind.track, [uri]))[uri];
    if (song == null) return const [];
    // One that is not sold here can stand in for itself with another.
    final found = [
      for (final version in [song, ...song.messages(13)])
        ?_recording(version, _files(version.messages(12))),
    ];
    if (found.isNotEmpty) return found;
    final listed = (await _aboutMany(_Kind.files, [uri]))[uri];
    final files = listed?.messages(1).map((file) => file.message(1));
    return [?_recording(song, _files(files ?? const []))];
  }

  static SpotifyRecording? _recording(
    WireMessage song,
    Map<int, String> files,
  ) => files.isEmpty || song.bytes(1).length != 16
      ? null
      : SpotifyRecording(
          id: _hex(song.bytes(1)),
          duration: Duration(milliseconds: song.signed(7)),
          files: files,
        );

  static Map<int, String> _files(Iterable<WireMessage> files) => {
    for (final file in files)
      if (_rates[file.number(2)] case final rate?
          when file.bytes(1).length == 20)
        rate: _hex(file.bytes(1)),
  };

  static String _hex(List<int> bytes) =>
      [for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0')].join();

  /// How long the song at [uri] is, once [SpotifyLibraryClient.find] has
  /// come by it.
  Duration? lengthOf(String uri) => switch (_songs[uri]?.duration) {
    final seconds? when seconds > 0 => Duration(seconds: seconds),
    _ => null,
  };

  /// Where [file] lies for the next hours; none when the account may not
  /// have it.
  Future<List<String>> addressesOf(String file) async {
    final response = await _ask(
      'GET',
      '/storage-resolve/files/audio/interactive/$file',
      accept: SpotifyLibraryClient._message,
    );
    return SpotifyLibraryClient._parse(
      response,
      (answer) => answer.number(1) != 0 ? const [] : [...answer.texts(2)],
    );
  }

  /// What a request to Spotify's own services goes out with now.
  Future<({String access, String badge})> requestPass() async =>
      (access: await _pass.access(_web), badge: await _pass.badge(_web) ?? '');

  /// What a player signs in with. [refused] is a token that was turned down.
  Future<({String access, String device})> playerPass({String? refused}) async {
    final access = await _pass.access(_web, refused: refused);
    return (access: access, device: _pass.session.device);
  }
}
