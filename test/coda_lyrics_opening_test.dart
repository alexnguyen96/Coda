import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/widgets/coda/coda_glyph.dart';

import 'support/coda_app.dart';
import 'support/tooltip_finder.dart';

final _cover = find.byKey(const ValueKey('coda-player-artwork'));
final _corner = find.byKey(const ValueKey('coda-player-small-artwork'));
final _small = find.byKey(const ValueKey('coda-cover-lyrics'));
final _large = find.byKey(const ValueKey('coda-lyrics'));
final _queue = find.byKey(const ValueKey('coda-queue'));
final _lyricsButton = find.byKey(const ValueKey('coda-player-lyrics'));
final _queueButton = find.byKey(const ValueKey('coda-player-queue'));
final _arrow = find.byKey(const ValueKey('now-playing-minimize'));
final _info = find.byWidgetPredicate(
  (widget) => widget is CodaGlyphIcon && widget.glyph == CodaGlyph.info,
);

const _lines = [
  'Made up words for the very first line',
  'A second one that is long enough to need three rows when it is large',
  'Short',
  '',
  'The verse after the pause',
  'And the last of them',
];

String _time(int second) => '00:${second.toString().padLeft(2, '0')}';

/// The same words without times, with one for each line and with one for each
/// word.
final _kinds = {
  'plain': _lines.join('\n'),
  'timed': [
    for (final (i, line) in _lines.indexed) '[${_time(i * 5)}.00]$line',
  ].join('\n'),
  'word timed': [
    for (final (i, line) in _lines.indexed)
      '[${_time(i * 5)}.00]${[for (final (j, word) in line.split(' ').indexed)
        if (word.isNotEmpty) '<${_time(i * 5)}.${(j * 5).toString().padLeft(2, '0')}>$word'].join(' ')}',
  ].join('\n'),
};

Future<void> _pump(
  WidgetTester tester, {
  String? lyrics,
  bool disableAnimations = false,
  MediaItem? item,
}) => pumpCoda(
  tester,
  home: NowPlayingScreen(
    metadataControllerFactory: () => PlayerMetadataController(
      readMetadata: (_) async => {'title': 'Style', 'lyrics': ?lyrics},
      parseLyrics: (raw) async => LyricsParser.parse(raw ?? ''),
    ),
  ),
  playerOpen: true,
  disableAnimations: disableAnimations,
  item: item ?? codaSong(),
  queue: [
    item ?? codaSong(),
    codaSong(id: 'next', title: 'Next'),
  ],
  playing: false,
);

Future<void> _settle(WidgetTester tester) => settleCoda(tester, 80);

Future<void> _partWay(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// How much of [part] shows, by all the fades around it.
double _shown(WidgetTester tester, Finder part) => tester
    .widgetList<FadeTransition>(
      find.ancestor(of: part, matching: find.byType(FadeTransition)),
    )
    .fold(1, (shown, fade) => shown * fade.opacity.value);

void main() {
  setUpCoda();

  for (final MapEntry(key: kind, value: lyrics) in _kinds.entries) {
    testWidgets('$kind lyrics fade in once the cover is out of the way', (
      tester,
    ) async {
      await _pump(tester, lyrics: lyrics);
      await _settle(tester);
      final cover = tester.getRect(_cover);
      final words = find.descendant(
        of: _large,
        matching: find.textContaining(_lines.first, findRichText: true),
      );

      await tester.tap(_lyricsButton);
      await tester.pump();
      var shown = 0.0;
      var top = double.infinity;
      var width = cover.width;
      var frames = 0;
      while (tester.binding.hasScheduledFrame && frames++ < 60) {
        await tester.pump(const Duration(milliseconds: 16));
        final small = tester.getSize(_corner).width;
        final now = _shown(tester, _large);
        // The cover only shrinks and the lyrics only come, after it.
        expect(small, lessThanOrEqualTo(width));
        expect(now, greaterThanOrEqualTo(shown));
        if (small > cover.width * 0.6) expect(now, 0);
        if (words.evaluate().isNotEmpty) {
          expect(tester.getTopLeft(words.first).dy, lessThanOrEqualTo(top));
          top = tester.getTopLeft(words.first).dy;
        }
        (shown, width) = (now, small);
      }
      await _settle(tester);
      expect(_shown(tester, _large), 1);

      // They are gone before the cover is back.
      await tester.tap(_corner);
      await tester.pump();
      for (var i = 0; i < 60 && _large.evaluate().isNotEmpty; i++) {
        final small = tester.getSize(_corner).width;
        if (small > cover.width * 0.6) expect(_shown(tester, _large), 0);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _settle(tester);
      expect(_large, findsNothing);
      expect(tester.getRect(_cover), cover);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('open small lyrics shrink away with the cover', (tester) async {
    await _pump(tester, lyrics: _kinds['timed']);
    await _settle(tester);
    await tester.tap(_cover);
    await _settle(tester);
    final before = tester.getRect(_small);
    final layout = tester.getSize(_small);

    await tester.tap(_lyricsButton);
    await _partWay(tester);
    // As one picture: smaller on the screen, laid out as they were.
    final cover = tester.getRect(_corner);
    expect(cover.width, lessThan(before.width));
    expect(tester.getRect(_small), rectMoreOrLessEquals(cover, epsilon: 0.5));
    expect(tester.getSize(_small), layout);
    expect(_shown(tester, _small), lessThan(1));
    expect(_small.hitTestable(), findsNothing);
    await _settle(tester);
    expect(_small, findsNothing);
    expect(_large, findsOneWidget);

    // Back where they came from, and from there to the cover.
    await tester.tap(_corner);
    await _settle(tester);
    expect(_large, findsNothing);
    expect(tester.getRect(_small), before);
    expect(_shown(tester, _small), 1);
    await tester.tap(_small);
    await _settle(tester);
    expect(_small, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a change of mind on the way ends in the right place', (
    tester,
  ) async {
    await _pump(tester, lyrics: _kinds['timed']);
    await _settle(tester);
    await tester.tap(_lyricsButton);
    await _partWay(tester);
    await tester.tap(_lyricsButton);
    await _settle(tester);
    expect(_large, findsNothing);
    expect(_cover, findsOneWidget);

    // Off to the queue instead.
    await tester.tap(_lyricsButton);
    await _partWay(tester);
    await tester.tap(_queueButton);
    await _settle(tester);
    expect(_queue, findsOneWidget);
    expect(_large, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the queue leaves the small lyrics behind', (tester) async {
    await _pump(tester, lyrics: _kinds['timed']);
    await _settle(tester);
    await tester.tap(_cover);
    await _settle(tester);
    await tester.tap(_queueButton);
    await _settle(tester);
    await tester.tap(_queueButton);
    await _settle(tester);
    expect(_small, findsNothing);
    expect(_cover.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without motion the lyrics are there at once', (tester) async {
    await _pump(tester, lyrics: _kinds['timed'], disableAnimations: true);
    await tester.pump();
    await tester.tap(_lyricsButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(_shown(tester, _large), 1);
    expect(_cover, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an i stands for the lyrics options where the arrow was', (
    tester,
  ) async {
    await _pump(tester, lyrics: _kinds['timed']);
    await _settle(tester);
    // The queue keeps its arrow.
    await tester.tap(_queueButton);
    await _settle(tester);
    final arrow = tester.getCenter(_arrow);
    expect(_info, findsNothing);
    await tester.tap(_queueButton);
    await _settle(tester);

    await tester.tap(_lyricsButton);
    await _settle(tester);
    expect(_arrow, findsNothing);
    expect(_info, findsOneWidget);
    expect(tester.getCenter(_info), arrow);
    // The words keep clear of any button, also after a while.
    await tester.pump(const Duration(seconds: 7));
    expect(_info.hitTestable(), findsOneWidget);

    expect(findByTooltip('Lyrics options'), findsOneWidget);
    await tester.tap(_info);
    await _settle(tester);
    expect(find.text('Lyrics timing'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
