import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/music_player_service.dart';

import 'support/music_player_automix_harness.dart';

const _tracks = testTracks;
const _until = waitUntil;

Duration _at(double seconds) =>
    Duration(milliseconds: (seconds * 1000).round());

SongLoop? get _loop => handler.songLoop.value;

List<int> get _seeks => [
  for (final (_, method, args) in native.calls)
    if (method == 'seek') args['position']! as int,
];

Future<void> _play() async {
  await handler.setQueueAndPlay(_tracks);
  await _until(() => handler.mediaItem.value?.duration != null);
}

/// Moves the engine to [seconds], as playing on would.
void _reach(double seconds) =>
    native.positions['music-player'] = _at(seconds).inMilliseconds;

void main() {
  setUpMusicPlayerHarness();

  test('the points keep their order and stay inside the song', () async {
    await _play();
    // B without A repeats from the start of the song.
    await handler.setLoopEnd(_at(4));
    expect(_loop, SongLoop(start: Duration.zero, end: _at(4)));

    // A too close to B, or after it, takes B away.
    await handler.setLoopStart(_at(3.8));
    expect(_loop, SongLoop(start: _at(3.8)));
    expect(_loop!.runs, isFalse);

    await handler.setLoopEnd(_at(2));
    expect(_loop, SongLoop(start: _at(3.8), end: _at(4.3)));
    await handler.setLoopStart(_at(-1));
    expect(_loop, SongLoop(start: Duration.zero, end: _at(4.3)));

    // The song is a minute long; its last quarter second never repeats.
    await handler.setLoopEnd(_at(90));
    expect(_loop!.end, _at(59.75));

    handler.clearLoop();
    expect(_loop, isNull);
  });

  test('a point is set where the song plays', () async {
    await _play();
    _reach(12.3);
    await handler.setLoopStart();
    _reach(15.6);
    await handler.setLoopEnd();
    expect(_loop, SongLoop(start: _at(12.3), end: _at(15.6)));
  });

  fakeTimeTest('goes back to A at B, each time', () async {
    await _play();
    await handler.setLoopStart(_at(10));
    await handler.setLoopEnd(_at(14));
    for (var round = 1; round <= 2; round++) {
      _reach(13.99);
      await _until(() => _seeks.length == round);
      expect(_seeks.last, 10000);
      expect(native.currentPosition('music-player'), 10000);
    }
    handler.clearLoop();
    _reach(14.5);
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(_seeks, hasLength(2));
  });

  fakeTimeTest('stays put while paused', () async {
    await _play();
    await handler.setLoopStart(_at(10));
    await handler.setLoopEnd(_at(14));
    _reach(13);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await handler.pause();
    _reach(14);
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(_seeks, isEmpty);
  });

  fakeTimeTest('no next song is prepared while a part repeats', () async {
    setGaplessEnabled(true);
    await _play();
    await handler.setLoopStart(_at(50));
    await handler.setLoopEnd(_at(59));
    await handler.seek(_at(50));
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(native.live, {'music-player'});

    handler.clearLoop();
    await handler.seek(_at(50));
    await _until(() => native.live.length == 2);
  });

  fakeTimeTest('a song that ends early starts again at A', () async {
    await _play();
    await handler.setLoopStart(_at(10));
    await handler.setLoopEnd(_at(59));
    await native.complete('music-player');
    await _until(() => _seeks.contains(10000));
    expect(handler.mediaItem.value?.id, 'one');
    expect(_loop, isNotNull);
    expect(handler.playbackState.value.playing, isTrue);
  });

  test('another song ends it', () async {
    await _play();
    await handler.setLoopEnd(_at(14));
    await handler.skipToNext();
    await _until(() => handler.mediaItem.value?.id == 'two');
    await _until(() => _loop == null);
  });

  group('repeat once', () {
    AudioServiceRepeatMode mode() => handler.playbackState.value.repeatMode;

    fakeTimeTest('plays the song one more time, then the next', () async {
      await _play();
      await handler.repeatOnce();
      expect(handler.repeatsOnce.value, isTrue);
      expect(mode(), AudioServiceRepeatMode.one);

      await native.complete('music-player');
      await _until(() => !handler.repeatsOnce.value);
      await _until(() => handler.playbackState.value.playing);
      expect(handler.mediaItem.value?.id, 'one');
      expect(mode(), AudioServiceRepeatMode.none);

      await native.complete('music-player');
      await _until(() => handler.mediaItem.value?.id == 'two');
      expect(mode(), AudioServiceRepeatMode.none);
    });

    test('ends when another song is chosen', () async {
      await _play();
      await handler.repeatOnce();
      await handler.skipToNext();
      await _until(() => handler.mediaItem.value?.id == 'two');
      await _until(() => !handler.repeatsOnce.value);
      expect(mode(), AudioServiceRepeatMode.none);
    });

    test('another mode takes its place', () async {
      await _play();
      await handler.repeatOnce();
      await handler.setRepeatMode(AudioServiceRepeatMode.one);
      expect(handler.repeatsOnce.value, isFalse);
      expect(mode(), AudioServiceRepeatMode.one);
      await handler.repeatOnce();
      await handler.setRepeatMode(AudioServiceRepeatMode.none);
      expect(handler.repeatsOnce.value, isFalse);
      expect(mode(), AudioServiceRepeatMode.none);
    });

    test('is not there without a song', () async {
      await handler.repeatOnce();
      expect(handler.repeatsOnce.value, isFalse);
    });
  });

  test('a station has no part to repeat', () async {
    await handler.setQueueAndPlay(const [
      PlayableMedia(
        id: 'radio:example',
        source: 'https://example.invalid/live',
        title: 'Example FM',
        artist: '',
        album: '',
        kind: MediaKind.radio,
      ),
    ]);
    await _until(() => handler.mediaItem.value?.id == 'radio:example');
    await handler.setLoopStart(_at(2));
    await handler.setLoopEnd(_at(5));
    expect(_loop, isNull);
    expect(
      handler.playbackState.value.processingState,
      isNot(AudioProcessingState.completed),
    );
  });
}
