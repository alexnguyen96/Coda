import 'dart:math' show Random;

import 'package:flutter/foundation.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/song_value_store.dart';

/// A song the listener does not want to hear by itself, with what names it
/// in a list.
@immutable
class HiddenSong {
  const HiddenSong({required this.title, required this.artist, this.cover});

  final String title;
  final String artist;

  /// The address of its cover; never a file of this device.
  final String? cover;

  String get key => LibraryDatabase.matchKeyFor(title, artist);

  @override
  bool operator ==(Object other) =>
      other is HiddenSong &&
      other.title == title &&
      other.artist == artist &&
      other.cover == cover;

  @override
  int get hashCode => Object.hash(title, artist, cover);
}

/// The hidden songs, by title and artist, so a song is hidden wherever it
/// comes from. Lists skip them and Autoplay never picks them; one chosen by
/// hand still plays. Unlike other stores of its kind this one keeps the
/// names, which its page lists.
class HiddenSongStore extends SongValueStore<HiddenSong> {
  HiddenSongStore({super.read, super.write}) : super(backupKey);

  static final instance = HiddenSongStore();

  /// The name of [exportJson]'s entry in the app's backup.
  static const backupKey = 'hidden_songs_v1';

  @override
  int get most => 2000;

  /// The hidden songs, the one hidden last first.
  List<HiddenSong> get songs => values.toList().reversed.toList();

  Future<void> hide(HiddenSong song) => save(song.key, song);

  Future<void> show(HiddenSong song) => remove(song.key);

  bool hides(String title, String artist) =>
      length > 0 &&
      valueFor(LibraryDatabase.matchKeyFor(title, artist)) != null;

  bool hidesMedia(PlayableMedia media) =>
      media.kind.isSong && hides(media.title, media.artist);

  /// [items] without the hidden ones and the place of [picked] among them.
  /// The picked song stays, as it was chosen by hand.
  (List<PlayableMedia>, int) without(
    List<PlayableMedia> items, {
    required int picked,
  }) {
    if (length == 0 || items.length < 2) return (items, picked);
    final kept = <PlayableMedia>[];
    var at = picked;
    for (final (index, item) in items.indexed) {
      if (index != picked && hidesMedia(item)) {
        if (index < picked) at--;
      } else {
        kept.add(item);
      }
    }
    return kept.length == items.length ? (items, picked) : (kept, at);
  }

  /// Where [songs] start in a new order: at a hidden one only by bad luck,
  /// when nearly all of them are.
  int shuffleStart(List<PlayableMedia> songs) =>
      shuffleStartWhere(songs.length, (index) => !hidesMedia(songs[index]));

  static int shuffleStartWhere(int length, bool Function(int index) wanted) {
    final random = Random();
    var start = random.nextInt(length);
    for (var tries = 0; tries < 20 && !wanted(start); tries++) {
      start = random.nextInt(length);
    }
    return start;
  }

  @override
  Object encodeValue(HiddenSong value) => {
    't': value.title,
    'a': value.artist,
    'c': ?value.cover,
  };

  @override
  HiddenSong? decodeValue(Object? json) => switch (json) {
    {'t': final String title, 'a': final String artist} => HiddenSong(
      title: title,
      artist: artist,
      cover: json['c'] as String?,
    ),
    _ => null,
  };
}
