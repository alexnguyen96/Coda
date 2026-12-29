import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/utils/playback_seek_preview.dart';
import 'package:mornye/widgets/coda/coda_player_layout.dart';
import 'package:mornye/widgets/coda/coda_scrubber.dart';
import 'package:mornye/widgets/mornye_player_actions_sheet.dart';
import 'package:mornye/widgets/mornye_playback_time.dart';

import 'support/coda_app.dart';

final _large = find.byKey(const ValueKey('coda-player-artwork'));
final _small = find.byKey(const ValueKey('coda-player-small-artwork'));
final _lyrics = find.byKey(const ValueKey('coda-lyrics'));
final _queue = find.byKey(const ValueKey('coda-queue'));
final _arrow = find.byKey(const ValueKey('coda-player-arrow'));
final _queueButton = find.byKey(const ValueKey('coda-player-queue'));

/// Where the seek line is: the middle of the band a finger can grab.
double _line(WidgetTester tester) =>
    tester.getCenter(find.byType(CodaScrubber)).dy;

Future<void> _pump(
  WidgetTester tester, {
  MediaItem? item,
  Size size = codaPhone,
  bool paper = false,
  bool disableAnimations = false,
  double textScale = 1,
}) => pumpCoda(
  tester,
  home: NowPlayingScreen(
    metadataControllerFactory: () => PlayerMetadataController(
      readMetadata: (_) async => {
        'title': 'Style',
        'lyrics': [
          for (var i = 0; i < 30; i++)
            '[00:${(i * 2).toString().padLeft(2, '0')}.00]Made up line $i',
        ].join('\n'),
      },
      parseLyrics: (raw) async => LyricsParser.parse(raw ?? ''),
    ),
  ),
  playerOpen: true,
  size: size,
  paper: paper,
  textScale: textScale,
  disableAnimations: disableAnimations,
  item: item ?? codaSong(),
  queue: [
    item ?? codaSong(),
    for (var i = 0; i < 12; i++) codaSong(id: 'q$i', title: 'Next $i'),
  ],
  // Paused, the lyrics keep their controls.
  playing: false,
);

/// Pumps past the soft end of a movement.
Future<void> _settle(WidgetTester tester) => settleCoda(tester, 80);

/// Pumps to the end of a movement and gives the seek line at each frame.
Future<List<double>> _follow(WidgetTester tester) async {
  final places = <double>[];
  for (var i = 0; i < 100; i++) {
    places.add(_line(tester));
    await tester.pump(const Duration(milliseconds: 16));
  }
  return places;
}

void main() {
  setUpCoda();

  for (final (name, open, panel) in [
    ('lyrics', _large, _lyrics),
    ('queue', _queueButton, _queue),
  ]) {
    testWidgets('the $name open and close as one smooth movement', (
      tester,
    ) async {
      await _pump(tester);
      final player = _line(tester);
      final cover = tester.getRect(_large);
      expect(cover.width, codaPhone.width);
      expect(player, moreOrLessEquals(cover.bottom, epsilon: 1));
      expect(_arrow, findsNothing);
      final seek = tester.state(find.byType(CodaScrubber));

      await tester.tap(open);
      await tester.pump();
      final down = await _follow(tester);
      final low = _line(tester);
      expect(low, greaterThan(player + 100));
      expect(panel, findsOneWidget);
      expect(_large, findsNothing);
      expect(tester.getSize(_small), const Size.square(48));
      for (var i = 1; i < down.length; i++) {
        expect(down[i], greaterThanOrEqualTo(down[i - 1] - 0.01));
        expect(down[i] - down[i - 1], lessThan((low - player) * 0.25));
      }
      // The panel ends over the arrow, and the arrow over the line.
      expect(tester.getRect(panel).bottom, lessThan(low - 20));
      expect(tester.getRect(_arrow).bottom, moreOrLessEquals(low, epsilon: 1));

      await tester.tap(_arrow);
      await tester.pump();
      final up = await _follow(tester);
      expect(_line(tester), player);
      expect(tester.getRect(_large), cover);
      expect(panel, findsNothing);
      expect(_arrow, findsNothing);
      for (var i = 1; i < up.length; i++) {
        expect(up[i], lessThanOrEqualTo(up[i - 1] + 0.01));
      }
      expect(
        tester.state(find.byType(CodaScrubber)),
        same(seek),
        reason: 'the seek line moves and is not made anew',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a finger draws the arrow up to the player', (tester) async {
    await _pump(tester);
    final player = _line(tester);
    await tester.tap(_large);
    await _settle(tester);
    final low = _line(tester);
    final from = tester.getCenter(_arrow);
    final finger = await tester.startGesture(from);
    await finger.moveBy(const Offset(0, -20));
    await tester.pump();
    final half = (from.dy - 20 + player) / 2;
    await finger.moveTo(Offset(from.dx, half));
    await tester.pump();
    expect(_line(tester), moreOrLessEquals((low + player) / 2, epsilon: 2));
    expect(_lyrics, findsOneWidget);
    // Held there, nothing goes on by itself.
    await tester.pump(const Duration(seconds: 1));
    expect(_line(tester), moreOrLessEquals((low + player) / 2, epsilon: 2));

    // At the cover's lower edge the player stands as it did.
    await finger.moveTo(Offset(from.dx, player));
    await tester.pump();
    expect(_line(tester), moreOrLessEquals(player, epsilon: 0.5));
    expect(tester.getSize(_large).width, codaPhone.width);
    await finger.up();
    await _settle(tester);
    expect(_lyrics, findsNothing);
    expect(_line(tester), player);

    // Let go early, the lyrics come back down.
    await tester.tap(_large);
    await _settle(tester);
    final again = await tester.startGesture(from);
    await again.moveBy(const Offset(0, -20));
    await again.moveBy(const Offset(0, -10));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_line(tester), lessThan(low));
    await tester.pump(const Duration(milliseconds: 200));
    await again.moveBy(Offset.zero);
    await again.up();
    await _settle(tester);
    expect(_lyrics, findsOneWidget);
    expect(_line(tester), low);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the small cover leads back too', (tester) async {
    await _pump(tester);
    await tester.tap(_large);
    await _settle(tester);
    await tester.tap(_small);
    await _settle(tester);
    expect(_large, findsOneWidget);
    expect(_small, findsNothing);
  });

  for (final paper in [true, false]) {
    testWidgets('without motion the lyrics are there at once '
        '(paper: $paper)', (tester) async {
      await _pump(
        tester,
        paper: paper,
        disableAnimations: true,
        size: paper ? codaKompakt : codaPhone,
      );
      final player = _line(tester);
      await tester.tap(_large);
      await tester.pump();
      final low = _line(tester);
      expect(low, greaterThan(player));
      expect(_large, findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(_line(tester), low);
      if (paper) {
        // E-ink changes once, when the finger lets go.
        final finger = await tester.startGesture(tester.getCenter(_arrow));
        await finger.moveBy(const Offset(0, -20));
        await finger.moveBy(const Offset(0, -120));
        await tester.pump();
        expect(_line(tester), low);
        await finger.up();
      } else {
        await tester.tap(_arrow);
      }
      await tester.pump();
      expect(_line(tester), player);
      expect(_lyrics, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, size, scale) in [
    ('a tiny screen', const Size(320, 380), 1.0),
    ('large type', codaKompakt, 2.0),
    ('a phone on its side', const Size(844, 390), 1.0),
  ]) {
    testWidgets('$name opens the lyrics and comes back', (tester) async {
      await _pump(tester, size: size, textScale: scale);
      expect(tester.takeException(), isNull);
      await tester.tap(_large);
      await _settle(tester);
      expect(_lyrics, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(_arrow);
      await _settle(tester);
      expect(_lyrics, findsNothing);
      expect(_large, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a new second takes the place of the last', (tester) async {
    await _pump(tester);
    final clocks = find.byType(MornyePlaybackTime);
    expect(clocks, findsNWidgets(2));
    for (final clock in clocks.evaluate()) {
      final time = find.descendant(
        of: find.byWidget(clock.widget),
        matching: find.byType(Text),
      );
      // One text, no digits that slide on their own.
      expect(time, findsOneWidget);
      expect(tester.widget<Text>(time).data, matches(RegExp(r'^-?\d:\d\d$')));
    }
  });

  group('names', () {
    /// The album and artist pages the player asks for.
    Future<List<String>> opened(WidgetTester tester, MediaItem item) async {
      final asked = <String>[];
      final metadata = PlayerMetadataController(
        readMetadata: (_) async => const {},
      );
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await pumpCoda(
        tester,
        home: Scaffold(
          body: Builder(
            builder: (context) => CodaPlayerLayout(
              mediaItem: item,
              metadata: metadata,
              seekPreview: preview,
              colorScheme: Theme.of(context).colorScheme,
              page: 0,
              landscape: false,
              artwork: const SizedBox(),
              expandedArtworkKey: GlobalKey(),
              compactArtworkKey: GlobalKey(),
              lyrics: const SizedBox(),
              lyricsOptions: null,
              controlsHidden: false,
              coverFills: false,
              coverBar: const SizedBox(),
              footer: const SizedBox(),
              onCoverTap: null,
              onPageChanged: (_) {},
              onMinimize: () {},
              onOpenAlbum: (item) => asked.add('album ${item.album}'),
              onOpenArtist: (item, place) =>
                  asked.add('artist ${artistNamedAt(place, item.artist!)}'),
            ),
          ),
        ),
        item: item,
        playing: false,
      );
      return asked;
    }

    testWidgets(
      'the song and the album open the album, an artist that artist',
      (tester) async {
        final asked = await opened(
          tester,
          codaSong(title: 'Song', artist: 'Ann, Bo', album: 'Cde'),
        );
        await tester.tap(find.text('Song'));
        expect(asked, ['album Cde']);
        asked.clear();
        final line = tester.getRect(find.text('Ann, Bo \u2013 Cde'));
        Future<void> at(double part) =>
            tester.tapAt(Offset(line.left + line.width * part, line.center.dy));
        await at(0.1);
        await at(0.42);
        await at(0.9);
        expect(asked, ['artist Ann', 'artist Bo', 'album Cde']);
      },
    );

    testWidgets('a station leads nowhere', (tester) async {
      final asked = await opened(
        tester,
        codaSong(
          title: 'Night Radio',
          artist: 'On air',
          album: 'Station',
          extras: const {'kind': 'radio'},
        ),
      );
      await tester.tap(find.text('Night Radio'));
      expect(asked, isEmpty);
    });

    testWidgets('no menu opens over the player', (tester) async {
      await _pump(tester);
      await tester.tap(find.text('Style'));
      await _settle(tester);
      expect(find.byType(MornyePlayerNavigationMenu), findsNothing);
      tester.takeException();
    });
  });
}
