import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:mornye/services/playable_media.dart';

/// A song that played: its entry in the queue it was in, and what plays it
/// again once that queue is gone.
typedef HeardSong = ({MediaItem item, PlayableMedia media});

/// What was heard, in that order, the current song last: the history over
/// the queue, as Apple Music keeps it.
///
/// It goes on from one album or playlist to the next and does not care for
/// shuffle. The player's own visit history serves Previous instead, and
/// starts again whenever the queue is put in another order.
class HeardSongs {
  static const _limit = 200;

  final _songs = <HeardSong>[];
  final _shown = ValueNotifier<List<MediaItem>>(const []);

  /// Queue entries, which can be told apart by identity.
  ValueListenable<List<MediaItem>> get songs => _shown;

  /// Starts over with [songs].
  void begin(Iterable<HeardSong> songs) {
    _songs
      ..clear()
      ..addAll(songs);
    _changed();
  }

  /// [item] started. One that starts again right after itself counts once.
  void add(MediaItem item, PlayableMedia media) {
    if (_songs.isNotEmpty && _songs.last.item.id == item.id) {
      if (identical(_songs.last.item, item)) return;
      _songs.removeLast();
    }
    _songs.add((item: item, media: media));
    _changed();
  }

  /// Playback goes back in the queue, and [again] follow once more: those
  /// that played last leave the history.
  void goBack(Iterable<MediaItem> again) {
    final next = Set<MediaItem>.identity()..addAll(again);
    final before = _songs.length;
    while (_songs.isNotEmpty && next.contains(_songs.last.item)) {
      _songs.removeLast();
    }
    if (_songs.length != before) _changed();
  }

  /// The queue holds [item] in the place of [old], with another cover, tags
  /// or file.
  void renew(MediaItem old, MediaItem item, PlayableMedia media) {
    var found = false;
    for (var i = 0; i < _songs.length; i++) {
      if (!identical(_songs[i].item, old)) continue;
      _songs[i] = (item: item, media: media);
      found = true;
    }
    if (found) _changed();
  }

  /// The file at [source] was deleted.
  void forget(String source) {
    final before = _songs.length;
    _songs.removeWhere((song) => song.media.source == source);
    if (_songs.length != before) _changed();
  }

  /// What plays [item] again; null once it left the history.
  PlayableMedia? mediaOf(MediaItem item) => _songs
      .where((song) => identical(song.item, item))
      .firstOrNull
      ?.media
      .chosenByListener;

  void _changed() {
    if (_songs.length > _limit) _songs.removeRange(0, _songs.length - _limit);
    _shown.value = List.unmodifiable(_songs.map((song) => song.item));
  }
}
