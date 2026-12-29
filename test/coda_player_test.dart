import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/utils/playback_seek_preview.dart';
import 'package:mornye/widgets/audio_output_button.dart';
import 'package:mornye/widgets/coda/coda_glyph.dart';
import 'package:mornye/widgets/coda/coda_player_layout.dart';
import 'package:mornye/widgets/coda/coda_scrubber.dart';
import 'package:mornye/widgets/mornye_player_actions_sheet.dart';
import 'package:mornye/widgets/mornye_playback_time.dart';
import 'package:mornye/widgets/mornye_player_details_sheet.dart';
import 'package:mornye/widgets/player_playback_controls.dart';
import 'package:mornye/widgets/player_volume_control.dart';

import 'support/coda_app.dart';
import 'support/tooltip_finder.dart';

final _large = find.byKey(const ValueKey('coda-player-artwork'));
final _small = find.byKey(const ValueKey('coda-player-small-artwork'));
final _lyrics = find.byKey(const ValueKey('coda-lyrics'));
final _queue = find.byKey(const ValueKey('coda-queue'));
final _queueButton = find.byKey(const ValueKey('coda-player-queue'));
final _lyricsButton = find.byKey(const ValueKey('coda-player-lyrics'));
final _words = find.byKey(const ValueKey('coda-cover-lyrics'));
final _menu = find.byKey(const ValueKey('coda-player-menu'));

class _Jumps extends CodaTestController {
  final jumps = <String>[];

  @override
  Future<void> jumpTo(int index) async => jumps.add('to $index');

  @override
  Future<void> next() async => jumps.add('next');

  @override
  Future<void> previous() async => jumps.add('previous');
}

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
  bool lyrics = true,
  CodaTestController? controller,
  AppSettings settings = codaTestSettings,
}) => pumpCoda(
  tester,
  home: NowPlayingScreen(
    metadataControllerFactory: () => PlayerMetadataController(
      readMetadata: (_) async => {
        'title': 'Style',
        if (lyrics)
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
  controller: controller,
  settings: settings,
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
    ('lyrics', _lyricsButton, _lyrics),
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
      expect(tester.getRect(panel).bottom, lessThan(low - 8));

      await tester.tap(open);
      await tester.pump();
      final up = await _follow(tester);
      expect(_line(tester), player);
      expect(tester.getRect(_large), cover);
      expect(panel, findsNothing);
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

  testWidgets('the cover gives way to its lyrics and comes back', (
    tester,
  ) async {
    await _pump(tester);
    final player = _line(tester);
    final cover = tester.getRect(_large);
    await tester.tap(_large);
    await _settle(tester);
    // In the cover's own place, with the rest of the player as it was.
    expect(tester.getRect(_words), cover);
    expect(_line(tester), player);
    expect(_lyrics, findsNothing);

    // Timed lyrics open where the song is, and all of them look the same.
    final lines = find.textContaining('Made up line');
    expect(lines, findsNWidgets(30));
    final last = tester.getRect(find.text('Made up line 29'));
    expect(last.bottom, lessThan(cover.bottom));
    expect(last.center.dx, moreOrLessEquals(cover.center.dx, epsilon: 1));
    final styles = {
      for (final line in tester.widgetList<Text>(lines))
        (line.style!.color, line.style!.fontWeight, line.style!.fontSize),
    };
    expect(styles.single.$1, Colors.white);

    // A finger scrolls them and does not close them.
    await tester.drag(_words, const Offset(0, 120));
    await _settle(tester);
    expect(_words, findsOneWidget);
    expect(
      tester.getRect(find.text('Made up line 29')).top,
      greaterThan(last.top + 80),
    );

    await tester.tap(_words);
    await _settle(tester);
    expect(_words, findsNothing);
    expect(tester.getRect(_large), cover);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the lyrics page takes over from the lyrics on the cover', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(_large);
    await _settle(tester);
    await tester.tap(_lyricsButton);
    await _settle(tester);
    expect(_words, findsNothing);
    expect(_lyrics, findsOneWidget);
    // And gives back to them, as they are where it came from.
    await tester.tap(_lyricsButton);
    await _settle(tester);
    expect(_words, findsOneWidget);
    expect(_lyrics, findsNothing);
    await tester.tap(_words);
    await _settle(tester);
    expect(_words, findsNothing);
    expect(_large, findsOneWidget);
  });

  testWidgets('a song without lyrics says so on its cover', (tester) async {
    // Looks for lyrics beside the file, one look at a time for each file.
    await _pump(tester, item: codaSong(id: 'bare'), lyrics: false);
    await tester.tap(_large);
    await _settle(tester);
    final note = find.text('No lyrics in this file');
    expect(note, findsOneWidget);
    await tester.tap(note);
    await _settle(tester);
    expect(note, findsNothing);
  });

  testWidgets('a station has no lyrics to open', (tester) async {
    await _pump(
      tester,
      item: codaSong(title: 'Night Radio', extras: const {'kind': 'radio'}),
    );
    expect(tester.widget<IconButton>(_lyricsButton).onPressed, isNull);
    await tester.tap(_large);
    await _settle(tester);
    expect(_words, findsNothing);
    expect(_lyrics, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final paper in [false, true]) {
    testWidgets('the row is output, lyrics, queue and menu '
        '(paper: $paper)', (tester) async {
      await _pump(tester, paper: paper, size: paper ? codaKompakt : codaPhone);
      final row = tester.getRect(
        find.byKey(const ValueKey('coda-player-footer')),
      );
      final places = [
        for (final button in [
          find.byType(AudioOutputButton),
          _lyricsButton,
          _queueButton,
          _menu,
        ])
          tester.getCenter(button).dx,
      ];
      final step = places[1] - places[0];
      for (var i = 1; i < places.length; i++) {
        expect(places[i] - places[i - 1], moreOrLessEquals(step, epsilon: 1));
      }
      expect(
        places.first - row.left,
        moreOrLessEquals(row.right - places.last, epsilon: 1),
      );
      expect(step, greaterThan(48));
    });
  }

  for (final paper in [false, true]) {
    testWidgets('shuffle and repeat stay by the controls over the queue '
        '(paper: $paper)', (tester) async {
      await _pump(tester, paper: paper);
      List<CodaGlyph> glyphs() => [
        for (final button in tester.widgetList<CodaGlyphButton>(
          find.byType(CodaGlyphButton).hitTestable(),
        ))
          button.glyph,
      ];
      expect(glyphs(), [CodaGlyph.shuffle, CodaGlyph.repeat]);
      final before = tester.getRect(find.byType(CodaModeButton).first);

      await tester.tap(_queueButton);
      await settleCoda(tester);
      // Each stands there once, and the queue's row has the rest.
      expect(
        glyphs(),
        unorderedEquals([
          CodaGlyph.shuffle,
          CodaGlyph.repeat,
          CodaGlyph.autoplay,
          CodaGlyph.mix,
        ]),
      );
      expect(
        tester.getRect(find.byType(CodaModeButton).first).left,
        before.left,
      );
      final more = find.byKey(const ValueKey('queue-more'));
      final row = [
        for (final glyph in [CodaGlyph.autoplay, CodaGlyph.mix])
          tester.getCenter(
            find.byWidgetPredicate(
              (widget) => widget is CodaGlyphButton && widget.glyph == glyph,
            ),
          ),
        tester.getCenter(more),
      ];
      expect(row.map((place) => place.dy).toSet(), hasLength(1));
      expect(
        row[1].dx - row[0].dx,
        moreOrLessEquals(row[2].dx - row[1].dx, epsilon: 1),
      );
      expect(find.text('Continue Playing'), findsNothing);
      expect(find.text('Next 0'), findsOneWidget);
    });
  }

  testWidgets('the menu leaves out what the player shows', (tester) async {
    await _pump(
      tester,
      item: codaSong(art: Uri.parse('https://example.com/cover.jpg')),
      // Hidden in another style, the volume is here all the same.
      settings: codaTestSettings.copyWith(playerShowVolume: false),
    );
    expect(find.byType(PlayerVolumeControl), findsOneWidget);
    await tester.tap(_menu);
    await _settle(tester);
    expect(find.text('Share lyrics'), findsOneWidget);
    expect(find.text('Equalizer'), findsOneWidget);
    for (final row in [
      'Lyrics',
      'Favorite',
      'View Cover',
      'Hide volume',
      'Show volume',
    ]) {
      expect(find.text(row), findsNothing, reason: row);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
    tester.takeException();
  });

  testWidgets('the small cover leads back too', (tester) async {
    await _pump(tester);
    await tester.tap(_lyricsButton);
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
      expect(_words, findsOneWidget);
      expect(_line(tester), player);
      await tester.tap(_lyricsButton);
      await tester.pump();
      final low = _line(tester);
      expect(low, greaterThan(player));
      expect(_large, findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(_line(tester), low);
      await tester.tap(_lyricsButton);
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
      expect(_words, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(_lyricsButton);
      await _settle(tester);
      expect(_lyrics, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(_lyricsButton);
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
              coverTapLabel: null,
              onCoverTap: null,
              onPageChanged: (_) {},
              onMinimize: () {},
              onOpenDetails: (item) => asked.add('details ${item.title}'),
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
      'the song opens its details, the album and an artist their pages',
      (tester) async {
        final asked = await opened(
          tester,
          codaSong(title: 'Song', artist: 'Ann, Bo', album: 'Cde'),
        );
        await tester.tap(find.text('Song'));
        expect(asked, ['details Song']);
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

    testWidgets('the name of an episode leads to its show', (tester) async {
      final asked = await opened(
        tester,
        codaSong(
          title: 'Episode',
          artist: 'Host',
          album: 'Show',
          extras: const {'kind': 'episode'},
        ),
      );
      await tester.tap(find.text('Episode'));
      expect(asked, ['album Show']);
    });

    testWidgets('the details open over the player, and not from its menu', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(find.text('Style'));
      await _settle(tester);
      expect(find.byType(MornyePlayerNavigationMenu), findsNothing);
      expect(find.byType(MornyePlayerDetailsSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(MornyePlayerDetailsSheet))).pop();
      await _settle(tester);
      expect(find.byType(MornyePlayerDetailsSheet), findsNothing);

      await tester.tap(find.byKey(const ValueKey('coda-player-menu')));
      await _settle(tester);
      expect(find.text('Go to Album'), findsOneWidget);
      expect(find.text('Details'), findsNothing);
      expect(find.byKey(const ValueKey('coda-menu-heavy-bar')), findsNothing);
      tester.takeException();
    });
  });

  testWidgets('the queue is locked from its menu', (tester) async {
    await _pump(tester);
    await tester.tap(_queueButton);
    await _settle(tester);
    expect(findByTooltip('Lock queue'), findsNothing);
    for (final label in ['Lock queue', 'Unlock queue', 'Lock queue']) {
      await tester.tap(find.byKey(const ValueKey('queue-more')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('coda-menu-heavy-bar')), findsNothing);
      await tester.tap(find.text(label));
      await _settle(tester);
      expect(
        find.byType(ReorderableDragStartListener),
        label == 'Lock queue' ? findsNothing : findsWidgets,
      );
    }
    tester.takeException();
  });

  testWidgets('no swipe changes the song', (tester) async {
    final controller = _Jumps();
    await _pump(tester, controller: controller);
    Future<void> swipe(Finder on) async {
      for (final way in [-1, 1]) {
        await tester.fling(on, Offset(way * 200, 0), 1500);
        await _settle(tester);
      }
    }

    await swipe(_large);
    await swipe(find.text('Style'));
    // The lyrics in the cover's place, then the queue with its small header.
    await tester.tap(_large);
    await _settle(tester);
    await swipe(_words);
    await tester.tap(_queueButton);
    await _settle(tester);
    await swipe(find.text('Style'));
    expect(controller.jumps, isEmpty);
    tester.takeException();
  });
}
