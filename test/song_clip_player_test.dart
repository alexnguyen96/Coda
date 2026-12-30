import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/song_clip_provider.dart';
import 'package:mornye/screens/song_clip_screen.dart';
import 'package:mornye/services/app_orientation.dart';
import 'package:mornye/services/song_clips.dart';
import 'package:mornye/widgets/mornye_player_actions_sheet.dart';
import 'package:mornye/widgets/player_clip_cover.dart';

import 'support/clip_fakes.dart';

const _song = MediaItem(
  id: 'song-1',
  title: 'Signal',
  artist: 'Band',
  duration: Duration(minutes: 3),
);
const _next = MediaItem(
  id: 'song-2',
  title: 'Harbor',
  artist: 'Band',
  duration: Duration(minutes: 3),
);

class _Clips extends SongClips {
  _Clips();

  final asked = <String>[];
  final closed = <String>[];
  int cancels = 0;
  bool reachable = true;
  Object? fails;
  Completer<void>? gate;
  Set<String> titles = {'Signal', 'Harbor'};

  @override
  void cancel() => cancels++;

  @override
  Future<OpenSongClip?> open(
    SongClipRequest request, {
    required List<String> extensions,
    required int maxHeight,
  }) async {
    asked.add('${request.title} ${extensions.join(',')} $maxHeight');
    await gate?.future;
    if (fails case final error?) throw error;
    return titles.contains(request.title)
        ? openClip(request.title, SongClipMap.same(const Duration(minutes: 2)))
        : null;
  }

  @override
  Future<bool> reaches(OpenSongClip clip) async => reachable;

  @override
  Future<void> close(OpenSongClip clip) async => closed.add(clip.clip.id);

  @override
  Future<void> dispose() async {}
}

void main() {
  late StreamController<MediaItem?> items;
  late StreamController<PlaybackState> states;
  late _Clips clips;
  late List<FakeClipPicture> pictures;
  late ProviderContainer container;
  MediaItem? item;
  var available = true;

  setUp(() {
    items = StreamController.broadcast();
    states = StreamController.broadcast();
    clips = _Clips();
    pictures = [];
    item = _song;
    available = true;
  });
  tearDown(() async {
    await items.close();
    await states.close();
  });

  ProviderContainer create() => container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      currentMediaItemProvider.overrideWith(() => _Item(items.stream, item)),
      playbackStateProvider.overrideWith((ref) => states.stream),
      songClipExtensionsProvider.overrideWithValue(
        available ? const ['example-a'] : const [],
      ),
      activeRemotePlaybackProvider.overrideWithValue(null),
      songClipsProvider.overrideWithValue(clips),
      songClipRequestProvider.overrideWithValue(
        () => item == null
            ? null
            : SongClipRequest(
                track: const {},
                title: item!.title,
                artist: item!.artist ?? '',
                length: item!.duration,
              ),
      ),
      clipPictureProvider.overrideWithValue((clip) {
        final picture = FakeClipPicture();
        pictures.add(picture);
        return picture;
      }),
    ],
  );

  Future<void> show(WidgetTester tester, Widget child) async {
    create();
    addTearDown(container.dispose);
    // The phone's connection is asked for the size of the picture.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => ['wifi'],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: child,
        ),
      ),
    );
    states.add(
      PlaybackState(
        playing: true,
        processingState: AudioProcessingState.ready,
        updatePosition: const Duration(seconds: 10),
      ),
    );
    await tester.pump();
  }

  Widget cover() => const Center(
    child: SizedBox.square(
      dimension: 320,
      child: PlayerClipCover(child: ColoredBox(color: Color(0xFF00FF00))),
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  SongClipNotifier notifier() => container.read(songClipProvider.notifier);
  SongClipState state() => container.read(songClipProvider);
  final picture = find.byKey(const ValueKey('fake-clip-picture'));

  Future<void> play(WidgetTester tester, MediaItem next) async {
    item = next;
    items.add(next);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('the video comes over the cover and stays on from song to song', (
    tester,
  ) async {
    await show(tester, cover());
    await settle(tester);
    expect(clips.asked, isEmpty, reason: 'videos are off');
    notifier().turnOn();
    await tester.pump();
    expect(find.text('Looking for the music video…'), findsOneWidget);
    await settle(tester);
    expect(clips.asked, ['Signal example-a 1080']);
    expect(state().shown, isTrue);
    expect(picture, findsOneWidget);
    expect(pictures.single.opened, isTrue);
    expect(pictures.single.playing, isTrue);
    expect(
      pictures.single.seeks.first,
      greaterThan(const Duration(seconds: 9)),
    );

    await play(tester, _next);
    expect(state().phase, SongClipPhase.looking);
    expect(pictures.single.disposed, isTrue);
    expect(clips.closed, ['Signal']);
    await settle(tester);
    expect(clips.asked.last, startsWith('Harbor'));
    expect(state().shown, isTrue);

    notifier().toggle();
    await tester.pump();
    expect(picture, findsNothing);
    expect(clips.closed, ['Signal', 'Harbor']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('songs skipped quickly are not looked up', (tester) async {
    await show(tester, cover());
    notifier().turnOn();
    await tester.pump(const Duration(milliseconds: 200));
    await play(tester, _next);
    await settle(tester);
    expect(clips.asked, hasLength(1));
    expect(clips.asked.single, startsWith('Harbor'));
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a video found too late is let go', (tester) async {
    clips.gate = Completer();
    await show(tester, cover());
    notifier().turnOn();
    await settle(tester);
    expect(clips.asked, hasLength(1));
    notifier().turnOff();
    clips.gate!.complete();
    await settle(tester);
    expect(state().phase, SongClipPhase.off);
    expect(pictures, isEmpty);
    expect(clips.closed, ['Signal']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a song without one says so for a moment', (tester) async {
    clips.titles = {};
    await show(tester, cover());
    notifier().turnOn();
    await settle(tester);
    expect(find.text('This song has no music video'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('This song has no music video'), findsNothing);
    expect(clips.asked, hasLength(1));
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failure can be tried again by a tap', (tester) async {
    clips.fails = StateError('busy');
    await show(tester, cover());
    notifier().turnOn();
    await settle(tester);
    expect(state().phase, SongClipPhase.failed);
    clips.fails = null;
    await tester.tap(find.textContaining('Tap to try again'));
    await settle(tester);
    expect(state().shown, isTrue);
    // One that breaks off while it plays says the same.
    pictures.single.failed.value = true;
    await tester.pump();
    expect(state().phase, SongClipPhase.failed);
    await settle(tester);
    expect(clips.asked, hasLength(2));
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('it stands still while nobody sees it', (tester) async {
    final seen = ValueNotifier(true);
    await show(
      tester,
      ValueListenableBuilder(
        valueListenable: seen,
        builder: (_, on, child) => TickerMode(enabled: on, child: child!),
        child: cover(),
      ),
    );
    notifier().turnOn();
    await settle(tester);
    expect(pictures.single.playing, isTrue);
    seen.value = false;
    await settle(tester);
    expect(pictures.single.playing, isFalse);
    await play(tester, _next);
    await settle(tester);
    expect(clips.asked, hasLength(1), reason: 'nobody would see it');
    seen.value = true;
    await settle(tester);
    expect(clips.asked, hasLength(2));
    expect(pictures.last.playing, isTrue);

    // The app goes away and comes back, and its addresses are closed.
    final binding = tester.binding;
    for (final step in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      binding.handleAppLifecycleStateChanged(step);
    }
    await tester.pump(const Duration(milliseconds: 10));
    expect(pictures.last.playing, isFalse);
    clips.reachable = false;
    for (final step in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(step);
    }
    await settle(tester);
    expect(clips.asked, hasLength(3));
    expect(pictures, hasLength(3));
    expect(pictures.last.playing, isTrue);
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('without an extension there is nothing to look for', (
    tester,
  ) async {
    available = false;
    await show(tester, cover());
    expect(container.read(songClipAvailableProvider), isFalse);
    notifier().turnOn();
    await settle(tester);
    expect(clips.asked, isEmpty);
    expect(state().phase, SongClipPhase.none);
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the menu switches it on and off', (tester) async {
    Widget menu() => const Scaffold(
      body: SingleChildScrollView(
        child: MornyePlayerActionsSheet(mediaItem: _song),
      ),
    );
    await show(tester, menu());
    expect(find.text('Show Music Video'), findsOneWidget);
    expect(find.text('Full Screen Video'), findsNothing);
    final viewer = Object();
    notifier()
      ..watch(viewer)
      ..turnOn();
    await settle(tester);
    expect(find.text('Hide Music Video'), findsOneWidget);
    expect(find.text('Full Screen Video'), findsOneWidget);
    notifier()
      ..turnOff()
      ..unwatch(viewer);
    await tester.pump();
    expect(find.text('Show Music Video'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('without an extension the menu does not name it', (tester) async {
    available = false;
    await show(
      tester,
      const Scaffold(
        body: SingleChildScrollView(
          child: MornyePlayerActionsSheet(mediaItem: _song),
        ),
      ),
    );
    expect(find.text('Show Music Video'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failure can be tried again over the whole screen', (
    tester,
  ) async {
    clips.fails = StateError('busy');
    await show(tester, const SongClipScreen());
    notifier().turnOn();
    await settle(tester);
    clips.fails = null;
    await tester.tap(find.textContaining('Tap to try again'));
    await settle(tester);
    expect(picture, findsOneWidget);
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('it opens over the whole screen, with controls after a tap', (
    tester,
  ) async {
    await show(tester, cover());
    notifier().turnOn();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('player-clip-full-screen')));
    await settle(tester);
    expect(find.byType(SongClipScreen), findsOneWidget);
    expect(pictures.single.playing, isTrue);
    double controls() => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(
                of: find.byTooltip('Pause'),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;
    expect(controls(), 1);
    expect(find.text('Signal'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(controls(), 0);
    await tester.tapAt(const Offset(400, 200));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controls(), 1);
    await tester.tap(find.byTooltip('Close'));
    await settle(tester);
    expect(find.byType(SongClipScreen), findsNothing);
    expect(state().shown, isTrue);
    notifier().turnOff();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a wide video lays a phone on its side', (tester) async {
    debugTabletOverride = false;
    addTearDown(() => debugTabletOverride = null);
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          asked.add(call.arguments);
        }
        return null;
      },
    );
    final observer = AppOrientationObserver();
    Route<void> page(String? name) => PageRouteBuilder<void>(
      settings: RouteSettings(name: name),
      pageBuilder: (_, _, _) => const SizedBox(),
    );
    final player = page(fullPlayerRouteName);
    final video = page(songClipRouteName);
    observer
      ..didPush(player, null)
      ..didPush(video, player)
      ..didPop(video, player);
    const sides = [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ];
    expect(asked, [
      ['DeviceOrientation.portraitUp', ...sides],
      sides,
      ['DeviceOrientation.portraitUp', ...sides],
    ]);
  });
}

class _Item extends CurrentMediaItemNotifier {
  _Item(this.items, this.first);

  final Stream<MediaItem?> items;
  final MediaItem? first;

  @override
  Stream<MediaItem?> build() async* {
    yield first;
    yield* items;
  }
}
