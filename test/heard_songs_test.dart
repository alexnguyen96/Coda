import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/music_player_provider.dart';

import 'support/music_player_automix_harness.dart';

void main() {
  setUpMusicPlayerHarness();

  /// The history as the queue page shows it, the current song last.
  Future<List<String>> heard() async => [
    for (final item in await handler.heardSongs.first) item.id,
  ];
  List<String> queued() => [for (final item in handler.queue.value) item.id];
  String? playing() => handler.mediaItem.value?.id;

  test(
    'an album is heard in its order, and Previous takes a song back',
    () async {
      await handler.setQueueAndPlay(testTracks);
      await handler.skipToNext();
      await handler.skipToNext();
      expect(await heard(), ['one', 'two', 'three']);

      await handler.skipToPrevious();
      expect(playing(), 'two');
      expect(await heard(), ['one', 'two']);
    },
  );

  test(
    'a song started from the middle has only what was heard behind it',
    () async {
      await handler.setQueueAndPlay(testTracks, initialIndex: 1);
      await handler.skipToNext();
      expect(await heard(), ['two', 'three']);

      // Back past where it started.
      await handler.skipToPrevious();
      await handler.skipToPrevious();
      expect(playing(), 'one');
      expect(await heard(), ['one']);
    },
  );

  test('shuffle keeps the order the songs were heard in', () async {
    await handler.setQueueAndPlay(testTracks);
    await handler.skipToNext();
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    expect(await heard(), ['one', 'two']);
    final next = queued()[1];
    await handler.skipToNext();
    expect(await heard(), ['one', 'two', next]);

    await handler.setShuffleMode(AudioServiceShuffleMode.none);
    expect(await heard(), ['one', 'two', next]);
  });

  test('a jump ahead leaves out what it passed', () async {
    await handler.setQueueAndPlay(testTracks);
    await handler.skipToQueueItem(2);
    expect(await heard(), ['one', 'three']);
  });

  test(
    'a tap goes back to a song, and the ones after it follow again',
    () async {
      await handler.setQueueAndPlay(testTracks);
      await handler.skipToNext();
      await handler.skipToNext();
      await handler.playHeardSong((await handler.heardSongs.first).first);
      expect(playing(), 'one');
      expect(queued(), ['one', 'two', 'three']);
      expect(await heard(), ['one']);
    },
  );

  test('a song shuffle put among the next ones passes over none', () async {
    await handler.setQueueAndPlay(testTracks);
    await handler.skipToNext();
    await handler.setShuffleMode(AudioServiceShuffleMode.all);
    // The worst case: it would come last.
    final first = (await handler.heardSongs.first).first;
    handler.moveQueueItem(handler.queue.value.indexOf(first), 2);
    expect(queued(), ['two', 'three', 'one']);

    await handler.playHeardSong(first);
    expect(playing(), 'one');
    expect(queued(), ['two', 'one', 'three']);
    expect(await heard(), ['one', 'two', 'one']);
  });

  test('the history goes on in the next album, whose songs stay', () async {
    await handler.setQueueAndPlay(testTracks.take(1).toList());
    await handler.setQueueAndPlay(testTracks.skip(1).toList());
    expect(await heard(), ['one', 'two']);

    await handler.playHeardSong((await handler.heardSongs.first).first);
    expect(playing(), 'one');
    expect(queued(), ['two', 'one', 'three']);
    expect(await heard(), ['one', 'two', 'one']);
  });

  test(
    'Clear leaves the current song, which enters once it has played',
    () async {
      await handler.setQueueAndPlay(testTracks);
      await handler.skipToNext();
      handler.clearHeardSongs();
      expect(await heard(), ['two']);
      expect(queued(), ['one', 'two', 'three']);
      expect(playing(), 'two');

      await handler.skipToNext();
      expect(await heard(), ['two', 'three']);
    },
  );

  test('a deleted file leaves the history, also from an old queue', () async {
    await handler.setQueueAndPlay(testTracks);
    await handler.skipToNext();
    await handler.setQueueAndPlay([testTracks.last]);
    expect(await heard(), ['one', 'two', 'three']);
    await handler.onSourceDeleted(testTracks[1].source);
    expect(await heard(), ['one', 'three']);
  });

  test('a queue from an earlier run comes with the songs behind it', () async {
    await handler.restoreSession(
      items: testTracks,
      index: 2,
      position: Duration.zero,
      shuffle: false,
    );
    expect(await heard(), ['one', 'two', 'three']);
    await handler.play();
    expect(await heard(), ['one', 'two', 'three']);
  });

  test('the queue page gets it without the current song', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final songs = container.listen(songsBeforeProvider, (_, _) {});
    List<String> shown() => [for (final item in songs.read()) item.id];
    await handler.setQueueAndPlay(testTracks);
    await pumpEventQueue();
    expect(shown(), isEmpty);
    await handler.skipToNext();
    await handler.skipToNext();
    await pumpEventQueue();
    expect(shown(), ['one', 'two']);
    await handler.skipToPrevious();
    await pumpEventQueue();
    expect(shown(), ['one']);
  });
}
