import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/app_state_database.dart';
import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/spotify_connect/connect_channel.dart';
import 'package:mornye/services/spotify_connect/connect_neighbours.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';
import 'package:mornye/services/stream_gateway.dart';
import 'package:mornye/widgets/cast_device_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_connect.dart';
import 'support/fake_neighbourhood.dart';
import 'support/music_player_automix_harness.dart'
    show AudioNative, FakeAutoMixAnalyzer;
import 'support/virtual_time.dart';

/// Counts what is opened to be played here.
class _Gateway extends Fake implements StreamGateway {
  final opened = <String>[];

  @override
  Future<String> open(PlayableMedia media) async {
    opened.add(media.title);
    return 'http://127.0.0.1:9/${media.title}/file.m4a';
  }

  @override
  Future<void> close(String mediaId) async {}

  @override
  final ValueListenable<LiveStreamInfo?> live = ValueNotifier(null);
}

class _Sessions extends Fake implements AppStateDatabase {
  @override
  Future<void> savePlaybackSession({
    required Uint8List mediaJson,
    required int index,
    required int positionMs,
    required bool shuffle,
    required String repeatMode,
  }) async {}

  @override
  Future<bool> updatePlaybackSessionState({
    required int index,
    required int positionMs,
    required bool shuffle,
    required String repeatMode,
  }) async => true;

  @override
  Future<void> clearPlaybackSession() async {}

  @override
  Future<void> archivePlaybackSession(Map<String, dynamic> media) async {}
}

/// The platform's own sender, with one television.
class _Platform implements CastTransport {
  final calls = <(String, Map<String, Object?>?)>[];
  final sent = StreamController<Object?>.broadcast(sync: true);

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    calls.add((method, arguments));
    switch (method) {
      case 'state':
        return {'connected': false};
      case 'discover' when (arguments ?? const {})['on'] == true:
        sent.add({
          'devices': [
            {'id': 'tv', 'name': 'Television'},
          ],
        });
      case 'connect':
        sent.add({'connected': true, 'deviceId': 'tv', 'deviceName': 'TV'});
      case 'disconnect':
        sent.add({'connected': false});
    }
    return null;
  }

  @override
  Stream<Object?> events() => sent.stream;

  Iterable<String> get names => calls.map((call) => call.$1);

  Object? get awake =>
      calls.lastWhere((call) => call.$1 == 'stayAwake').$2?['on'];
}

PlayableMedia _song(String name) => PlayableMedia.streamedFromTrack(
  Track(
    id: 'id-$name',
    source: 'fixture',
    name: name,
    artistName: 'Artist',
    albumName: 'Album',
    isrc: 'ISRC-$name',
    duration: 60,
  ),
);

const _file = PlayableMedia(
  id: 'file',
  source: '/music/gone.flac',
  title: 'File',
  artist: 'Artist',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late VirtualTime time;
  late AudioNative native;
  late _Gateway gateway;
  late _Platform platform;
  late FakeConnect spotify;
  late SpotifyConnect connect;
  late CastOutput output;
  late MusicPlayerRuntime runtime;
  late MusicPlayerHandler handler;
  late List<WantedSong> wanted;

  setUp(() {
    time = VirtualTime();
    autoMixStopwatch = time.stopwatch;
    addTearDown(() => autoMixStopwatch = Stopwatch.new);
    gateway = _Gateway();
    platform = _Platform();
    wanted = [];
    time.zone.run(() {
      final clock = time.stopwatch()..start();
      DateTime now() => DateTime(2026).add(clock.elapsed);
      spotify = FakeConnect()..now = now;
      native = AudioNative(time.stopwatch)..install();
      connect =
          SpotifyConnect(
            channel: (talk) =>
                ConnectChannel(talk: talk, dial: spotify.dial, now: now),
            neighbours: ConnectNeighbours(browser: (_) => FakeNeighbourhood()),
            now: now,
          )..use(
            ConnectAccount(
              talk: spotify.talk,
              find: (song) async {
                wanted.add(song);
                return song.title == 'Unknown'
                    ? null
                    : 'spotify:track:${song.title}';
              },
            ),
          );
      output = CastOutput(
        transport: platform,
        connect: connect,
        nativePicker: false,
      );
      runtime = MusicPlayerRuntime(
        settings: const AppSettings(
          musicHaptics: false,
          autoplay: false,
          autoMix: false,
          gaplessPlayback: false,
        ),
        dependencies: PlaybackDependencies(
          streamGateway: gateway,
          sessionDatabase: _Sessions(),
          songFile: (_, _) async => null,
        ),
      );
      handler = MusicPlayerHandler(
        runtime: runtime,
        castOutput: output,
        autoMixAnalyzer: FakeAutoMixAnalyzer(),
        autoplayLibraryLoader: (_) async => const [],
      );
    });
  });

  tearDown(() async {
    connect.use(null);
    await handler.dispose();
    await runtime.dispose();
    output.dispose();
  });

  Future<void> until(bool Function() ready, String reason) async {
    for (var i = 0; i < 1000; i++) {
      if (ready()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Playback did not reach $reason: ${spotify.told}');
  }

  String? title() => handler.mediaItem.value?.title;
  bool playing() =>
      handler.playbackState.value.playing &&
      handler.playbackState.value.processingState.name == 'ready';
  int plays() => spotify.told.where((told) => told == 'play kitchen').length;

  void playerTest(String description, Future<void> Function() body) =>
      test(description, () => time.run(body));

  playerTest('the queue moves to a speaker and plays there by name', () async {
    await handler.setQueueAndPlay([_song('One'), _song('Two'), _file]);
    await until(() => native.playing.contains('music-player'), 'the phone');
    expect(gateway.opened, ['One']);

    await output.connect('spotify:kitchen');
    await until(() => plays() == 1, 'the speaker');
    expect(native.playing, isEmpty);
    expect(spotify.played, [
      'spotify:track:One',
      'spotify:track:Two',
      'spotify:track:File',
    ]);
    expect(wanted.first.isrc, 'ISRC-One');
    expect(wanted.first.source, startsWith('stream://track/fixture/'));
    spotify.plays('spotify:track:One', length: 60000);
    await until(playing, 'the first song');
    expect(output.deviceName, 'Kitchen');
    expect(output.kind, CastKind.spotify);

    // The speaker goes on by itself, also to a song whose file is gone.
    await Future<void>.delayed(const Duration(seconds: 5));
    spotify.plays('spotify:track:Two', length: 60000);
    await until(() => title() == 'Two' && playing(), 'the second song');
    await Future<void>.delayed(const Duration(seconds: 5));
    spotify.plays('spotify:track:File', length: 60000);
    await until(() => title() == 'File' && playing(), 'the file');
    expect(plays(), 1);
    expect(gateway.opened, ['One']);

    await handler.skipToPrevious();
    await until(() => plays() == 2, 'the song before');
    expect(title(), 'Two');
    expect(spotify.played.first, 'spotify:track:Two');
    spotify.plays('spotify:track:Two', length: 60000, session: 'two');
    await until(playing, 'the song before');
    await handler.pause();
    expect(spotify.told.last, 'pause kitchen');

    // Back on the phone it waits.
    await output.command('disconnect');
    await until(() => gateway.opened.last == 'Two', 'the phone');
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(title(), 'Two');
    expect(native.playing, isEmpty);
  });

  playerTest('a song Spotify does not have gives way to the next', () async {
    final notices = <UnplayableSong>[];
    runtime.unplayableSongs.listen(notices.add);
    await output.connect('spotify:kitchen');
    await handler.setQueueAndPlay([_song('Unknown'), _song('Two')]);
    await until(() => plays() == 1, 'the next song');
    expect(title(), 'Two');
    expect(notices, [(format: 'Spotify Connect', skipped: true, absent: true)]);
    expect(gateway.opened, isEmpty);
  });

  playerTest('both kinds of receivers are listed, and one is used', () async {
    await output.discover(true, kinds: CastKind.others);
    await until(() => output.devices.length == 3, 'all devices');
    expect(
      [for (final device in output.devices) (device.name, device.kind)],
      [
        ('Television', CastKind.cast),
        ('Den', CastKind.spotify),
        ('Kitchen', CastKind.spotify),
      ],
    );
    // The platform only hears of the kinds it knows.
    expect(
      platform.calls.last.$2?['kinds'],
      isNot(contains(SpotifyConnect.kind)),
    );

    await output.connect('spotify:kitchen');
    expect(output.deviceName, 'Kitchen');
    expect(platform.names, isNot(contains('disconnect')));
    expect(platform.awake, isTrue);
    // It looks for others on, and says that none of its own is in use.
    platform.sent.add({'connected': false});
    expect(output.connected, isTrue);

    await output.connect('tv');
    expect(output.deviceId, 'tv');
    expect(output.kind, CastKind.cast);
    expect(connect.connected, isFalse);
    await output.command('volume', {'volume': 0.5});
    expect(platform.calls.last.$1, 'volume');

    await output.connect('spotify:den');
    expect(platform.names, contains('disconnect'));
    expect(output.deviceName, 'Den');
    expect(output.hasVolume, isFalse);
    await output.command('disconnect');
    expect(output.connected, isFalse);
    expect(platform.awake, isFalse);
    await output.discover(false);
    expect(output.devices, isEmpty);
  });

  test('the speakers are named while an account is linked', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      castKindNames(en, CastKind.others, output),
      'AirPlay, DLNA, FCast, BluOS and Spotify Connect',
    );
    expect(castKindNames(en, {CastKind.cast}, output), 'Google Cast');
    connect.use(null);
    expect(
      castKindNames(en, CastKind.others, output),
      'AirPlay, DLNA, FCast and BluOS',
    );
  });
}
