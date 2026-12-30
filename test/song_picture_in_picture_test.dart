import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/lock_player_state.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/lock_player_feed.dart';
import 'package:mornye/services/song_picture_in_picture.dart';
import 'package:mornye/widgets/song_picture_in_picture_host.dart';
import 'package:mornye/widgets/song_window.dart';

const _channel = MethodChannel('com.zarz.mornye/picture_in_picture');

class _Handler extends BaseAudioHandler {
  void plays(bool playing) => playbackState.add(
    PlaybackState(
      playing: playing,
      processingState: AudioProcessingState.ready,
    ),
  );
}

/// Keeps counts of its layouts and holds text, as a page would.
class _Page extends StatefulWidget {
  const _Page(this.sizes);

  final List<Size> sizes;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    widget.sizes.add(MediaQuery.sizeOf(context));
    return TextButton(
      onPressed: () => setState(() => _count++),
      child: Text('Pressed $_count'),
    );
  }
}

void main() {
  const on = AppSettings(pictureInPicture: true);
  late List<Object?> asked;

  void answer(TestWidgetsFlutterBinding binding, {Object? supported = true}) {
    asked = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      asked.add(call.method == 'want' ? call.arguments : call.method);
      return call.method == 'supported' ? supported : null;
    });
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );
  }

  Future<void> tell(TestWidgetsFlutterBinding binding, bool shown) =>
      binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall('shown', shown)),
        (_) {},
      );

  group('the window', () {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();

    test('is offered while something plays and the setting is on', () async {
      answer(binding);
      final pip = SongPictureInPicture(android: true);
      final handler = _Handler();
      pip
        ..bind(handler)
        ..configure(const AppSettings());
      handler.plays(true);
      await pumpEventQueue();
      expect(asked, isEmpty);

      pip.configure(on);
      await pumpEventQueue();
      expect(asked, [true]);
      // Another report of the same play says nothing new.
      handler.plays(true);
      await pumpEventQueue();
      expect(asked, [true]);
      handler.plays(false);
      await pumpEventQueue();
      expect(asked, [true, false]);
      handler.plays(true);
      await pumpEventQueue();
      pip.configure(const AppSettings());
      await pumpEventQueue();
      expect(asked, [true, false, true, false]);
      handler.plays(false);
      handler.plays(true);
      await pumpEventQueue();
      expect(asked, hasLength(4));
    });

    test('is not offered with another player or on an iPhone', () async {
      answer(binding);
      final handler = _Handler()..plays(true);
      SongPictureInPicture(android: true)
        ..bind(handler)
        ..configure(on.copyWith(playerMode: 'external'));
      final phone = SongPictureInPicture(android: false)
        ..bind(handler)
        ..configure(on);
      await pumpEventQueue();
      expect(asked, isEmpty);
      expect(await phone.supported(), isFalse);
    });

    test('is there unless the phone says that it is not', () async {
      final pip = SongPictureInPicture(android: true);
      answer(binding, supported: false);
      expect(await pip.supported(), isFalse);
      answer(binding, supported: null);
      expect(await pip.supported(), isTrue);
    });

    test('follows the song only while it shows', () async {
      answer(binding);
      final pip = SongPictureInPicture(android: true)
        ..bind(_Handler())
        ..configure(on);
      expect(pip.feed.active, isFalse);
      await tell(binding, true);
      expect(pip.shown.value, isTrue);
      expect(pip.feed.active, isTrue);
      await tell(binding, false);
      expect(pip.shown.value, isFalse);
      expect(pip.feed.active, isFalse);
    });
  });

  group('the app', () {
    const phone = Size(400, 800);
    const small = Size(120, 180);
    late SongPictureInPicture pip;
    late List<Size> sizes;

    Future<void> pump(WidgetTester tester) async {
      tester.view
        ..physicalSize = phone
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      sizes = [];
      pip = SongPictureInPicture(android: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentMediaItemProvider.overrideWith(_NoItem.new),
            playbackStateProvider.overrideWith((ref) => const Stream.empty()),
          ],
          child: MaterialApp(
            builder: (context, child) =>
                SongPictureInPictureHost(pictureInPicture: pip, child: child!),
            home: _Page(sizes),
          ),
        ),
      );
    }

    testWidgets('waits at its own size under the window', (tester) async {
      await pump(tester);
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(seconds: 2));
      sizes.clear();

      pip.shown.value = true;
      await tester.pump();
      tester.view.physicalSize = small;
      await tester.pump();
      expect(find.byType(SongWindow), findsOneWidget);
      expect(tester.getSize(find.byType(SongWindow)), small);
      expect(find.byType(TextButton), findsNothing);
      expect(
        tester.getSize(find.byType(TextButton, skipOffstage: false)),
        phone,
      );

      // Android says so before the window has grown back.
      pip.shown.value = false;
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SongWindow), findsOneWidget);
      tester.view.physicalSize = phone;
      await tester.pump();
      expect(find.byType(SongWindow), findsNothing);
      expect(find.text('Pressed 1'), findsOneWidget);
      expect(sizes.toSet().difference({phone}), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps its size when the window was small before the word', (
      tester,
    ) async {
      await pump(tester);
      await tester.pump(const Duration(seconds: 2));
      tester.view.physicalSize = small;
      await tester.pump();
      pip.shown.value = true;
      await tester.pump();
      expect(
        tester.getSize(find.byType(TextButton, skipOffstage: false)),
        phone,
      );
      // It grows before Android says so.
      tester.view.physicalSize = phone;
      await tester.pump();
      expect(find.byType(SongWindow), findsOneWidget);
      pip.shown.value = false;
      await tester.pump();
      expect(find.byType(SongWindow), findsNothing);
      expect(tester.getSize(find.byType(TextButton)), phone);
    });

    testWidgets('comes back in another size too', (tester) async {
      await pump(tester);
      pip.shown.value = true;
      tester.view.physicalSize = small;
      await tester.pump();
      pip.shown.value = false;
      // Beside another app now.
      tester.view.physicalSize = const Size(400, 300);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SongWindow), findsNothing);
      expect(tester.getSize(find.byType(TextButton)), const Size(400, 300));
    });
  });

  group('the song', () {
    late LockPlayerFeed feed;
    var now = 0;

    LockPlayerState at(int seconds, {double speed = 1, String id = 'a'}) =>
        LockPlayerState(
          song: LockPlayerSong(
            id: id,
            title: 'A rather long title of a song',
            artist: 'Artist',
            length: const Duration(minutes: 3),
          ),
          playing: speed > 0,
          position: Duration(seconds: seconds),
          at: now,
          speed: speed,
        );

    Future<void> pump(WidgetTester tester, Size size) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      now = 0;
      feed = LockPlayerFeed()
        ..state.value = at(0)
        ..lyrics.value = const LockPlayerLyrics('a', [
          LockPlayerLine(10, 'The first line of the song, long enough to wrap'),
          LockPlayerLine(14, 'The second line'),
          LockPlayerLine(20, 'The last line'),
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: SongWindow(feed: feed, clock: () => now),
        ),
      );
    }

    Future<void> pass(WidgetTester tester, int seconds) async {
      now += seconds * 1000;
      await tester.pump(Duration(seconds: seconds));
    }

    for (final size in [
      const Size(108, 162),
      const Size(160, 240),
      const Size(320, 480),
      // Android may give another shape than was asked.
      const Size(200, 120),
    ]) {
      testWidgets('shows its cover, then its lines, at $size', (tester) async {
        await pump(tester, size);
        expect(find.byIcon(Icons.music_note), findsOneWidget);
        expect(find.text('Artist'), findsOneWidget);
        await pass(tester, 10);
        expect(find.byIcon(Icons.music_note), findsNothing);
        expect(find.textContaining('The first line'), findsOneWidget);
        expect(find.text('The second line'), findsOneWidget);
        await pass(tester, 4);
        expect(find.textContaining('The first line'), findsNothing);
        expect(find.text('The second line'), findsOneWidget);
        expect(find.text('The last line'), findsOneWidget);
        await pass(tester, 6);
        expect(find.text('The second line'), findsNothing);
        expect(find.text('The last line'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('stands still while it is paused', (tester) async {
      await pump(tester, const Size(160, 240));
      await pass(tester, 11);
      feed.state.value = at(11, speed: 0);
      await tester.pump();
      await pass(tester, 60);
      expect(find.textContaining('The first line'), findsOneWidget);
    });

    testWidgets('does not show the lines of the song before', (tester) async {
      await pump(tester, const Size(160, 240));
      feed.state.value = at(12, id: 'b');
      await tester.pump();
      expect(find.textContaining('The first line'), findsNothing);
      expect(find.byIcon(Icons.music_note), findsOneWidget);
    });
  });
}

class _NoItem extends CurrentMediaItemNotifier {
  @override
  Stream<MediaItem?> build() => Stream.value(null);
}
