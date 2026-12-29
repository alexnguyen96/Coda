import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/playing_playlist_provider.dart';
import 'package:mornye/providers/queue_history_provider.dart';
import 'package:mornye/services/playable_media.dart';

import 'support/music_player_automix_harness.dart';

/// Songs of one album, or with [album] null each of its own.
List<PlayableMedia> _songs(String name, int count, {String? album}) => [
  for (var i = 1; i <= count; i++)
    PlayableMedia(
      id: '$name$i',
      source: '/$name$i.flac',
      title: '$name $i',
      // A guest on one song does not make it another album.
      artist: i == 2 ? 'Artist, Guest' : 'Artist',
      album: album ?? 'Album of $name$i',
      trackNumber: i,
    ),
];

final _album = _songs('a', 6, album: 'Record');
final _playlist = _songs('p', 6);
final _own = _songs('own', 1).single;

void main() {
  setUpMusicPlayerHarness();

  List<String> history({bool playlist = false}) => [
    for (final item in handler.queueHistory(playlist: playlist).songs) item.id,
  ];
  List<String> queued() => [for (final item in handler.queue.value) item.id];
  String? playing() => handler.mediaItem.value?.id;
  Future<void> shuffle(bool on) => handler.setShuffleMode(
    on ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
  );
  Future<void> tap(String id) => handler.playHeardSong(
    handler.queueHistory().songs.firstWhere((item) => item.id == id),
  );

  group('An album', () {
    test('started at its fifth song has the four before it', () async {
      await handler.setQueueAndPlay(_album, initialIndex: 4);
      expect(history(), ['a1', 'a2', 'a3', 'a4']);
      expect(handler.queueHistory().ordered, isTrue);

      await handler.skipToNext();
      expect(history(), ['a1', 'a2', 'a3', 'a4', 'a5']);
      await tap('a2');
      expect(playing(), 'a2');
      expect(history(), ['a1']);
      expect(queued(), [for (final song in _album) song.id]);
    });

    test('shuffled has what was really heard, in that order', () async {
      await handler.setQueueAndPlay(_album, initialIndex: 4);
      await handler.skipToNext();
      await shuffle(true);
      expect(history(), ['a5']);
      expect(handler.queueHistory().ordered, isFalse);
      final next = queued()[1];
      await handler.skipToNext();
      expect(history(), ['a5', 'a6']);
      expect(playing(), next);

      // Back in its order, it is the album again.
      await shuffle(false);
      final at = queued().indexOf(next);
      expect(history(), queued().take(at));
    });

    test('takes the place of the history before it', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.skipToNext();
      await handler.setQueueAndPlay(_album);
      expect(history(), isEmpty);
      await shuffle(true);
      expect(history(), isEmpty);
    });

    test('is still there after the app was closed', () async {
      await handler.restoreSession(
        items: _album,
        index: 4,
        position: Duration.zero,
        shuffle: false,
      );
      expect(history(), ['a1', 'a2', 'a3', 'a4']);
    });

    test('goes on into what Autoplay adds, without skipped songs', () async {
      final more = [
        for (final song in _songs('more', 3))
          PlayableMedia.fromJson({...song.toJson(), 'autoplay': true})!,
      ];
      await handler.setQueueAndPlay([
        ..._album.take(2),
        ...more,
      ], initialIndex: 2);
      expect(history(), ['a1', 'a2']);
      await handler.skipToQueueItem(4);
      expect(history(), ['a1', 'a2', 'more1']);
    });
  });

  group('A playlist', () {
    test('starts without a history and records what is heard', () async {
      await handler.setQueueAndPlay(_playlist, initialIndex: 2);
      expect(history(), isEmpty);
      await handler.skipToNext();
      // A jump ahead leaves out what it passed.
      await handler.skipToQueueItem(5);
      expect(history(), ['p3', 'p4']);
      expect(handler.queueHistory().ordered, isFalse);

      await handler.skipToPrevious();
      expect(playing(), 'p5');
      expect(history(), ['p3', 'p4']);
    });

    test('keeps the order songs were heard in under shuffle', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.skipToNext();
      await shuffle(true);
      expect(history(), ['p1']);
      final next = queued()[1];
      await handler.skipToNext();
      await handler.skipToNext();
      expect(history(), ['p1', 'p2', next]);
      await shuffle(false);
      expect(history(), ['p1', 'p2', next]);
    });

    test('goes on when another of its songs is picked from it', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.setQueueAndPlay(_playlist, initialIndex: 4);
      expect(history(), ['p1']);
      // The page's own list loads after the song has started.
      await handler.playWithQueue(
        _playlist[2],
        (_) async => (items: _playlist, index: 2),
      );
      await waitUntil(() => queued().length == 6);
      await pumpEventQueue();
      expect(history(), ['p1', 'p5']);
      // They are songs of this queue, so a tap goes back to one.
      await tap('p1');
      expect(handler.playbackState.value.queueIndex, 0);
      expect(queued(), [for (final song in _playlist) song.id]);
    });

    test('another one starts without a history', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.skipToNext();
      await handler.setQueueAndPlay(_songs('q', 3));
      expect(history(), isEmpty);
      await handler.skipToNext();
      expect(history(), ['q1']);
    });

    test('of one album\'s songs is still a playlist', () async {
      await handler.setQueueAndPlay(_album, initialIndex: 4);
      expect(history(playlist: true), isEmpty);
    });

    test('has no history left after the app was closed', () async {
      for (final shuffled in [false, true]) {
        await handler.restoreSession(
          items: _playlist,
          index: 3,
          position: Duration.zero,
          shuffle: shuffled,
          replaceStoppedQueue: true,
        );
        expect(history(), isEmpty);
        await handler.play();
        expect(history(), isEmpty);
        await handler.skipToNext();
        expect(history(), ['p4']);
        await handler.setQueueAndPlay(_songs('q', 3));
        await handler.stop();
      }
    });

    test('a song shuffle put among the next ones passes over none', () async {
      final songs = _playlist.take(3).toList();
      await handler.setQueueAndPlay(songs);
      await handler.skipToNext();
      await shuffle(true);
      // The worst case: it would come last.
      final first = handler.queueHistory().songs.single;
      handler.moveQueueItem(handler.queue.value.indexOf(first), 2);
      expect(queued(), ['p2', 'p3', 'p1']);
      await tap('p1');
      expect(playing(), 'p1');
      expect(queued(), ['p2', 'p1', 'p3']);
      expect(history(), ['p1', 'p2']);
    });

    test('Clear empties it, and the current song enters later', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.skipToNext();
      handler.clearHeardSongs();
      expect(history(), isEmpty);
      expect(playing(), 'p2');
      expect(queued(), hasLength(6));
      await handler.skipToNext();
      expect(history(), ['p2']);
    });

    test('loses a deleted file', () async {
      await handler.setQueueAndPlay(_playlist);
      await handler.skipToNext();
      await handler.skipToNext();
      await handler.onSourceDeleted(_playlist.first.source);
      expect(history(), ['p2']);
    });
  });

  for (final (name, list) in [('album', _album), ('playlist', _playlist)]) {
    test('a song put in the queue by hand is no part of the $name', () async {
      await handler.setQueueAndPlay(list);
      await handler.enqueue(_own, playNext: true);
      expect(queued().take(3), [list[0].id, 'own1', list[1].id]);
      await handler.skipToNext();
      expect(playing(), 'own1');
      expect(history(), [list[0].id]);
      await handler.skipToNext();
      expect(history(), [list[0].id]);
      await handler.skipToNext();
      expect(history(), [list[0].id, list[1].id]);
      expect(handler.queueHistory().ordered, name == 'album');
    });
  }

  test('albums of one name by two artists are no album', () {
    PlayableMedia by(String artist) => PlayableMedia(
      id: artist,
      source: '/$artist.flac',
      title: 'Song',
      artist: artist,
      album: 'Greatest Hits',
      albumArtist: artist,
    );
    expect(playsAlbum([by('One'), by('Two')]), isFalse);
    expect(playsAlbum([by('One'), by('One')]), isTrue);
    expect(playsAlbum([by('One')]), isFalse);
    expect(playsAlbum(testTracks), isFalse);
  });

  test('the queue page follows the player', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final shown = container.listen(queueHistoryProvider, (_, _) {});
    List<String> songs() => [for (final item in shown.read().songs) item.id];
    await handler.setQueueAndPlay(_album, initialIndex: 2);
    await pumpEventQueue();
    expect(songs(), ['a1', 'a2']);
    await handler.skipToNext();
    await pumpEventQueue();
    expect(songs(), ['a1', 'a2', 'a3']);
    await shuffle(true);
    await pumpEventQueue();
    expect(songs(), ['a3']);
    await shuffle(false);

    // The same songs, played as a playlist.
    await container
        .read(playingPlaylistProvider.notifier)
        .follow('mine', () => handler.setQueueAndPlay(_album, initialIndex: 4));
    await pumpEventQueue();
    expect(shown.read().ordered, isFalse);
    expect(songs(), isNot(contains('a1')));
  });
}
