import 'package:audio_service/audio_service.dart';

/// Lyrics looked for online, for songs that stream. The player, the lock
/// screen and the widgets each read the song that plays, so they share one
/// search, and a song that comes again within the last [size] has its lyrics
/// at once. A search that found nothing or failed is made again.
class StreamedLyrics {
  StreamedLyrics(this._search, {this.size = 20});

  final Future<String> Function(MediaItem item) _search;
  final int size;
  final _songs = <String, Future<String>>{};

  Future<String> of(MediaItem item) async {
    final search = _songs.remove(item.id) ?? _search(item);
    _songs[item.id] = search;
    if (_songs.length > size) _songs.remove(_songs.keys.first);
    var found = false;
    try {
      final lyrics = await search;
      found = lyrics.trim().isNotEmpty;
      return lyrics;
    } finally {
      if (!found && identical(_songs[item.id], search)) {
        _songs.remove(item.id);
      }
    }
  }
}
