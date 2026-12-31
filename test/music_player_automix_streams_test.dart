import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_song_gateway.dart';
import 'support/music_player_automix_harness.dart';
import 'support/virtual_time.dart';

PlayableMedia _song(String name) => PlayableMedia.streamedFromTrack(
  Track(
    id: name,
    source: 'fixture',
    name: name,
    artistName: 'Artist',
    albumName: 'Album of $name',
    duration: 60,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late VirtualTime time;
  late AudioNative native;
  late FakeSongGateway gateway;
  late FakeAutoMixAnalyzer analyzer;
  late MusicPlayerRuntime runtime;
  late MusicPlayerHandler handler;

  setUp(() {
    time = VirtualTime();
    autoMixStopwatch = time.stopwatch;
    addTearDown(() => autoMixStopwatch = Stopwatch.new);
    gateway = FakeSongGateway();
    time.zone.run(() {
      native = AudioNative(time.stopwatch)..install();
      runtime = MusicPlayerRuntime(
        settings: const AppSettings(
          musicHaptics: false,
          autoplay: false,
          autoMix: true,
        ),
        dependencies: PlaybackDependencies(
          streamGateway: gateway,
          songFile: (_, _) async => null,
        ),
      );
      runtime.configure(runtime.settings);
      handler = MusicPlayerHandler(
        runtime: runtime,
        autoMixAnalyzer: analyzer = FakeAutoMixAnalyzer()..matchBeats = true,
        autoMixEffectRenderer: FakeEffectRenderer(),
        autoplayLibraryLoader: (_) async => const [],
      );
    });
  });

  tearDown(() async {
    await handler.dispose();
    await runtime.dispose();
  });

  Future<void> until(bool Function() ready, String reason) async {
    for (var i = 0; i < 1000; i++) {
      if (ready()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Playback did not reach $reason');
  }

  final one = FakeSongGateway.address('One');
  final two = FakeSongGateway.address('Two');

  /// Plays One, with Two after it, from [seconds] on.
  Future<void> play(int seconds) async {
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(() => native.playing.contains('music-player'), 'the first');
    native.positions['music-player'] = seconds * 1000;
    native.clocks['music-player'] = time.stopwatch()..start();
  }

  void playerTest(String description, Future<void> Function() body) =>
      test(description, () => time.run(body));

  playerTest('songs that are whole here mix on their beats', () async {
    gateway.files.addAll({one: '/kept/one.m4a', two: '/kept/two.m4a'});
    await play(50);
    await until(() => native.sources.containsValue(two), 'the next song');
    await until(() => analyzer.calls.length == 2, 'both songs heard');
    expect(analyzer.calls, ['/kept/one.m4a', '/kept/two.m4a']);
    await until(() => handler.mediaItem.value?.title == 'Two', 'the mix');
    expect(handler.playbackState.value.speed, closeTo(120 / 124, 0.0001));
    // Both go on until the first has faded out.
    expect(gateway.closed, isEmpty);
    await until(() => gateway.closed.isNotEmpty, 'the end of the mix');
    expect(gateway.closed, [one]);
    expect(native.live, isNot(contains('music-player')));
    expect(gateway.opened, ['One', 'Two']);
  });

  playerTest('a mix waits for songs on their way, as long as it can', () async {
    gateway.coming.add('Two');
    await play(5);
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(gateway.opened, ['One'], reason: 'nothing is here yet');
    gateway.files[one] = '/kept/one.m4a';
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(gateway.opened, ['One'], reason: 'the next one is still coming');
    gateway
      ..coming.clear()
      ..files[two] = '/kept/two.m4a';
    await until(() => analyzer.calls.length == 2, 'both songs heard');
    expect(gateway.opened, ['One', 'Two']);
  });

  playerTest('songs that are never whole here crossfade', () async {
    await play(15);
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(gateway.opened, ['One']);
    await until(() => native.sources.containsValue(two), 'the next song');
    expect(analyzer.calls, isEmpty);
    native.positions['music-player'] = 50000;
    await until(() => handler.mediaItem.value?.title == 'Two', 'the mix');
    expect(native.playing, hasLength(2));
    expect(handler.playbackState.value.speed, 1);
  });

  playerTest('a stream opened for a mix that is off ends', () async {
    gateway.files.addAll({one: '/kept/one.m4a', two: '/kept/two.m4a'});
    await play(40);
    await until(() => analyzer.calls.length == 2, 'a prepared mix');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await handler.pause();
    await until(() => gateway.closed.contains(two), 'the end of the stream');
    expect(gateway.closed, isNot(contains(one)));
  });
}
