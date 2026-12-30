import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/hidden_songs.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/music_player_service.dart';

import 'support/music_player_automix_harness.dart';

const _tracks = testTracks;
const _two = HiddenSong(title: 'Two', artist: 'Artist');
const _three = HiddenSong(title: 'Three', artist: 'Artist');

List<String> get _queue => [for (final item in handler.queue.value) item.id];
String? get _playing => handler.mediaItem.value?.id;

HiddenSongStore _store([Map<String, String>? file]) => HiddenSongStore(
  read: () async => file?['json'],
  write: (json) async => file?['json'] = json,
);

void main() {
  group('the store', () {
    test('hides a song wherever it comes from', () async {
      final store = _store();
      await store.hide(
        const HiddenSong(title: 'Two', artist: 'Artist', cover: 'https://x'),
      );
      expect(store.hides('two ', 'ARTIST'), isTrue);
      expect(store.hides('Two', 'Someone else'), isFalse);
      expect(store.hidesMedia(_tracks[1]), isTrue);
      expect(store.hidesMedia(_tracks[0]), isFalse);
      expect(
        store.hidesMedia(
          const PlayableMedia(
            id: 'episode',
            source: 'https://example.invalid/two.mp3',
            title: 'Two',
            artist: 'Artist',
            kind: MediaKind.episode,
          ),
        ),
        isFalse,
      );
      await store.show(_two);
      expect(store.hides('Two', 'Artist'), isFalse);
    });

    test('keeps the songs, newest first, and a backup adds to them', () async {
      final file = <String, String>{};
      final store = _store(file);
      await store.hide(_two);
      await store.hide(_three);
      final again = _store(file);
      await again.load();
      expect(again.songs, [_three, _two]);

      final other = _store();
      await other.hide(const HiddenSong(title: 'Own', artist: 'Artist'));
      await other.restoreFromBackup((await store.exportJson())!);
      expect(other.songs.map((song) => song.title), ['Three', 'Two', 'Own']);
      await other.restoreFromBackup('{"broken": [1]}');
      await other.restoreFromBackup('no json');
      expect(other.length, 3);
    });

    test('a list keeps the picked song and its place', () async {
      final store = _store();
      expect(store.without(_tracks, picked: 2), (_tracks, 2));
      await store.hide(_two);
      final (after, at) = store.without(_tracks, picked: 2);
      expect(after.map((song) => song.id), ['one', 'three']);
      expect(at, 1);
      final (picked, place) = store.without(_tracks, picked: 1);
      expect(picked, _tracks);
      expect(place, 1);
    });

    test('a new order does not start at a hidden song', () async {
      final store = _store();
      await store.hide(_two);
      for (var i = 0; i < 50; i++) {
        expect(store.shuffleStart(_tracks), isNot(1));
      }
      expect(HiddenSongStore.shuffleStartWhere(1, (_) => false), 0);
    });
  });

  group('the player', () {
    setUpMusicPlayerHarness();
    final store = HiddenSongStore.instance;
    setUp(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => null,
          ),
    );
    tearDown(() async {
      for (final song in store.songs) {
        await store.show(song);
      }
    });

    test('a list leaves hidden songs out, but not the tapped one', () async {
      await store.hide(_two);
      await handler.setQueueAndPlay(_tracks);
      expect(_queue, ['one', 'three']);

      await handler.setQueueAndPlay(_tracks, initialIndex: 1);
      expect(_queue, ['one', 'two', 'three']);
      expect(_playing, 'two');
    });

    test('so does a list that loads after its first song', () async {
      await store.hide(_two);
      await handler.playWithQueue(
        _tracks[2],
        (_) async => (items: _tracks, index: 2),
      );
      await waitUntil(() => _queue.length == 2);
      expect(_queue, ['one', 'three']);
      expect(handler.playbackState.value.queueIndex, 1);
    });

    test('a list added to the queue too, one song by hand not', () async {
      await store.hide(_two);
      await handler.setQueueAndPlay([_tracks[0]]);
      await handler.enqueueAll(_tracks.sublist(1));
      expect(_queue, ['one', 'three']);
      await handler.enqueueAll([_tracks[1]]);
      expect(_queue, contains('two'));
    });

    test('hiding the playing song goes on to the next', () async {
      await handler.setQueueAndPlay(_tracks, initialIndex: 1);
      await store.hide(_two);
      await handler.songHidden(_two);
      await waitUntil(() => _playing == 'three');
      expect(_queue, ['one', 'three']);
      expect(handler.playbackState.value.queueIndex, 1);
    });

    test('hiding another song only takes it out of the queue', () async {
      await handler.setQueueAndPlay(_tracks);
      await store.hide(_two);
      await handler.songHidden(_two);
      expect(_playing, 'one');
      expect(_queue, ['one', 'three']);
      await handler.skipToNext();
      await waitUntil(() => _playing == 'three');
    });

    test('Autoplay does not pick it', () async {
      await store.hide(_two);
      autoplayLoader = (_) async => _tracks;
      setAutoplayEnabled(true);
      await handler.setQueueAndPlay([_tracks[0]]);
      await waitUntil(() => _queue.length > 1);
      expect(_queue, ['one', 'three']);
    });
  });
}
