import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/reverb.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/media3_playback_deck.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/music_playback_deck.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/playback_deck.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/playback_tempo_sheet.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/music_player_automix_harness.dart'
    show AudioNative, FakeAutoMixAnalyzer;
import 'support/virtual_time.dart';

const _media3 = MethodChannel('com.zarz.mornye/media3_player');

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// Android's own player as far as these tests need it.
class _Media3 {
  _Media3() {
    _messenger.setMockMethodCallHandler(_media3, (call) async {
      calls.add(call);
      final arguments = call.arguments as Map<Object?, Object?>;
      switch (call.method) {
        case 'create':
          _messenger.setMockStreamHandler(
            EventChannel(
              'com.zarz.mornye/media3_player/events/${arguments['playerId']}',
            ),
            MockStreamHandler.inline(
              onListen: (_, sink) => sinks['${arguments['playerId']}'] = sink,
            ),
          );
          return {'audioSessionId': 7};
        case 'setSource':
          source = '${arguments['uri']}';
          return {'durationMs': 60000};
        case 'play':
          sinks['${arguments['playerId']}']?.success({
            'event': 'state',
            'state': 'playing',
          });
        case 'seek':
          position = (arguments['positionMs']! as num).toInt();
        case 'getPosition':
          return position;
        case 'getDuration':
          return 60000;
      }
      return null;
    });
  }

  final calls = <MethodCall>[];
  final sinks = <String, MockStreamHandlerEventSink>{};
  String? source;
  int position = 0;

  List<Object?> get rooms => [
    for (final call in calls)
      if (call.method == 'setReverb')
        (call.arguments as Map<Object?, Object?>)['configuration'],
  ];
}

const _hall = {'enabled': true, 'mix': 0.35, 'size': 0.85, 'damping': 0.3};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(() {
    playbackReverb.value = null;
    playbackReverbRefused.value = false;
    playbackSpeed.value = 1;
    playbackPitch.value = PlaybackPitch.none;
    playbackTempoSupport.value = PlaybackTempoSupport.full;
    Media3PlaybackDeck.debugResetAvailability();
    _messenger.setMockMethodCallHandler(_media3, null);
  });

  group('settings', () {
    test('songs play as recorded until a room is chosen', () {
      const settings = AppSettings();
      expect(settings.reverbRoom, isNull);
      expect(AppSettings.fromJson(const {}).reverb, ReverbPreset.off);
      expect(
        settings.copyWith(reverb: ReverbPreset.hall).reverbRoom,
        ReverbRoom.hall,
      );
      final own = settings.copyWith(
        reverb: ReverbPreset.custom,
        reverbMix: 0.5,
        reverbSize: 1,
        reverbDamping: 0,
      );
      expect(AppSettings.fromJson(own.toJson()).reverbRoom, own.ownReverbRoom);
      // None of the room is heard, so nothing has to play through one.
      expect(own.copyWith(reverbMix: 0).reverbRoom, isNull);
    });

    test('a saved value out of range is put right', () {
      final settings = AppSettings.fromJson(const {
        'reverb': 'cathedral',
        'reverbMix': 7,
        'reverbSize': 'large',
        'reverbDamping': -1,
      });
      expect(settings.reverb, ReverbPreset.off);
      expect(settings.reverbMix, 1);
      expect(settings.reverbSize, 0.6);
      expect(settings.reverbDamping, 0);
    });
  });

  group('players', () {
    test('Android songs move to the engine that has a reverb', () async {
      final native = _Media3();
      final deck = Media3PlaybackDeck(playerId: 'one');
      await deck.setFileSource('/song.flac');
      expect(native.rooms, isEmpty);
      playbackReverb.value = ReverbRoom.hall;
      await Future<void>.delayed(Duration.zero);
      expect(native.rooms, [_hall]);
      playbackReverb.value = null;
      await Future<void>.delayed(Duration.zero);
      expect(native.rooms.last, {'enabled': false});
      await deck.dispose();

      // A player made later starts in the room, before its first song.
      playbackReverb.value = ReverbRoom.small;
      native.calls.clear();
      final later = Media3PlaybackDeck(playerId: 'two');
      await later.setFileSource('/song.flac');
      final methods = [for (final call in native.calls) call.method];
      expect(methods.indexOf('setReverb'), isNonNegative);
      expect(
        methods.indexOf('setReverb'),
        lessThan(methods.indexOf('setSource')),
      );
      await later.dispose();
    });

    test('iPhone songs get the room, and one may refuse it', () async {
      final sent = <Object?>[];
      var refuse = false;
      for (final name in [
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers.global/events',
      ]) {
        _messenger.setMockMethodCallHandler(
          MethodChannel(name),
          (_) async => null,
        );
      }
      const effects = MethodChannel('xyz.luan/audioplayers');
      _messenger.setMockMethodCallHandler(effects, (call) async {
        final arguments = call.arguments as Map<Object?, Object?>;
        final events = 'xyz.luan/audioplayers/events/${arguments['playerId']}';
        switch (call.method) {
          case 'create':
            _messenger.setMockMethodCallHandler(
              MethodChannel(events),
              (_) async => null,
            );
          case 'setSourceUrl':
            unawaited(
              _messenger.handlePlatformMessage(
                events,
                const StandardMethodCodec().encodeSuccessEnvelope({
                  'event': 'audio.onPrepared',
                  'value': true,
                }),
                (_) {},
              ),
            );
          case 'getDuration':
            return 60000;
          case 'setReverb':
            sent.add(arguments['configuration']);
            if (refuse) throw PlatformException(code: 'DarwinAudioError');
        }
        return null;
      });
      final deck = AudioplayersPlaybackDeck(
        playerId: 'reverb-darwin',
        pitchAvailable: true,
        reverbAvailable: true,
      );
      await deck.setFileSource('/song.flac');
      expect(sent, isEmpty);
      playbackReverb.value = ReverbRoom.hall;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent, [_hall]);
      expect(playbackReverbRefused.value, isFalse);

      refuse = true;
      await deck.setFileSource('/protected.m4a');
      expect(sent, hasLength(2));
      expect(playbackReverbRefused.value, isTrue);
      refuse = false;
      await deck.setFileSource('/song.flac');
      expect(playbackReverbRefused.value, isFalse);

      playbackReverb.value = null;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent.last, {'enabled': false});
      final count = sent.length;
      await deck.setFileSource('/other.flac');
      expect(sent, hasLength(count));
      await deck.dispose();
    });
  });

  group('music player', () {
    late VirtualTime time;
    late AudioNative native;
    late _Media3 media3;
    late MusicPlayerRuntime runtime;
    late MusicPlayerHandler handler;

    String address(String name) => 'https://music.example.invalid/$name.mp3';

    PlayableMedia song(String name, {MediaKind kind = MediaKind.song}) =>
        PlayableMedia(
          id: name,
          source: address(name),
          title: name,
          artist: 'Artist',
          kind: kind,
        );

    setUp(() {
      time = VirtualTime();
      autoMixStopwatch = time.stopwatch;
      addTearDown(() => autoMixStopwatch = Stopwatch.new);
      time.zone.run(() {
        native = AudioNative(time.stopwatch)..install();
        media3 = _Media3();
        runtime = MusicPlayerRuntime(
          settings: const AppSettings(
            musicHaptics: false,
            autoplay: false,
            autoMix: false,
            gaplessPlayback: false,
          ),
          dependencies: PlaybackDependencies(
            isAndroid: true,
            synchronizePlaybackState: () async {},
          ),
        );
        runtime.configure(runtime.settings);
        handler = MusicPlayerHandler(
          runtime: runtime,
          autoMixAnalyzer: FakeAutoMixAnalyzer(),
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

    void setReverb(ReverbPreset preset) {
      final previous = runtime.settings;
      runtime.configure(previous.copyWith(reverb: preset));
      handler.applySettings(previous);
    }

    void playerTest(String description, Future<void> Function() body) =>
        test(description, () => time.run(body));

    playerTest('the playing song goes on in the room where it was', () async {
      await handler.setQueueAndPlay([song('One'), song('Two')]);
      await until(
        () => native.playing.contains('music-player'),
        'the first song',
      );
      await handler.seek(const Duration(seconds: 20));
      setReverb(ReverbPreset.hall);
      await until(() => media3.source == address('One'), 'the other engine');
      await until(
        () => media3.calls.any((call) => call.method == 'play'),
        'sound there',
      );
      expect(media3.position, greaterThanOrEqualTo(20000));
      expect(native.playing, isNot(contains('music-player')));
      expect(media3.rooms, [_hall]);
      expect(handler.mediaItem.value?.title, 'One');

      // Another room, and none, change the running song.
      final loads = media3.calls.where((call) => call.method == 'setSource');
      expect(loads, hasLength(1));
      setReverb(ReverbPreset.room);
      setReverb(ReverbPreset.off);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(media3.rooms.last, {'enabled': false});
      expect(loads, hasLength(1));
      expect(native.playing, isNot(contains('music-player')));

      // The next song is back on the phone's own player.
      await handler.skipToNext();
      await until(
        () => native.playing.contains('music-player'),
        'the second song',
      );
    });

    playerTest('a paused song waits for Play', () async {
      await handler.setQueueAndPlay([song('One')]);
      await until(
        () => native.playing.contains('music-player'),
        'the first song',
      );
      await handler.pause();
      setReverb(ReverbPreset.room);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(media3.source, isNull);
      await handler.play();
      await until(() => media3.source == address('One'), 'the other engine');
    });

    playerTest('an episode stays dry', () async {
      setReverb(ReverbPreset.hall);
      await handler.setQueueAndPlay([
        song('Episode', kind: MediaKind.episode),
        song('One'),
      ]);
      await until(() => native.playing.contains('music-player'), 'the episode');
      expect(playbackReverb.value, isNull);
      expect(media3.source, isNull);
      await handler.skipToNext();
      await until(() => media3.source == address('One'), 'the song');
      expect(playbackReverb.value, ReverbRoom.hall);
    });
  });

  group('controls', () {
    Future<ProviderContainer> open(
      WidgetTester tester, {
      bool mornye = false,
      AppSettings settings = const AppSettings(),
    }) async {
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [initialSettingsProvider.overrideWithValue(settings)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: mornye
                ? MornyeTheme.build(Brightness.dark, accent: MornyeAccent.blue)
                : AppTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: SingleChildScrollView(child: PlaybackTempoControls()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    const slowed = ValueKey('playback-slowed-reverb');
    bool switched(WidgetTester tester) =>
        tester.widget<SettingsSwitchItem>(find.byKey(slowed)).value;

    for (final mornye in [false, true]) {
      testWidgets('choosing a room, and an own one ($mornye)', (tester) async {
        final container = await open(tester, mornye: mornye);
        AppSettings settings() => container.read(settingsProvider);
        await tester.tap(find.text('Hall').hitTestable().first);
        await tester.pumpAndSettle();
        expect(settings().reverb, ReverbPreset.hall);
        expect(
          find.byKey(const ValueKey('playback-reverb-size')),
          findsNothing,
        );

        await tester.tap(find.text('Custom').hitTestable().first);
        await tester.pumpAndSettle();
        final size = find.byKey(const ValueKey('playback-reverb-size'));
        final rect = tester.getRect(size);
        final gesture = await tester.startGesture(rect.center);
        await gesture.moveBy(const Offset(40, 0));
        await tester.pump();
        await gesture.moveTo(rect.centerRight);
        await tester.pump();
        // Heard while dragging, saved on release.
        expect(playbackReverb.value?.size, 1);
        expect(settings().reverbSize, 0.6);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(settings().reverbSize, 1);
        expect(settings().reverbMix, 0.3);

        await tester.tap(find.text('Reset'));
        await tester.pumpAndSettle();
        expect(settings().reverb, ReverbPreset.off);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Slowed + Reverb is one switch', (tester) async {
      final container = await open(tester);
      expect(switched(tester), isFalse);
      await tester.tap(find.byKey(slowed));
      await tester.pumpAndSettle();
      final settings = container.read(settingsProvider);
      expect(settings.playbackSpeed, slowedReverbSpeed);
      expect(settings.playbackKeepPitch, isFalse);
      expect(settings.reverb, ReverbPreset.hall);
      expect(switched(tester), isTrue);
      expect(
        playbackTempoSettingsSummary(
          lookupAppLocalizations(const Locale('en')),
          settings,
        ),
        '0.85x, Pitch follows speed, Reverb',
      );
      // Another speed is no longer it.
      container.read(settingsProvider.notifier).setPlaybackSpeed(1.25);
      await tester.pumpAndSettle();
      expect(switched(tester), isFalse);
      container.read(settingsProvider.notifier).setPlaybackSpeed(0.85);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(slowed));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).playbackSpeed, 1);
      expect(container.read(settingsProvider).reverb, ReverbPreset.off);
    });

    testWidgets('it says when this song has none', (tester) async {
      await open(
        tester,
        settings: const AppSettings(reverb: ReverbPreset.hall),
      );
      const note = "This song can't play with reverb on this phone.";
      expect(find.text(note), findsNothing);
      playbackReverbRefused.value = true;
      await tester.pumpAndSettle();
      expect(find.text(note), findsOneWidget);
    });

    testWidgets('an output the app has no hand in turns it off', (
      tester,
    ) async {
      playbackTempoSupport.value = PlaybackTempoSupport.none;
      final container = await open(tester);
      await tester.tap(find.text('Hall').first, warnIfMissed: false);
      await tester.tap(find.byKey(slowed), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).reverb, ReverbPreset.off);
    });
  });
}
