import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/widgets/coda/coda_glyph.dart';
import 'package:mornye/widgets/coda/coda_lyric_flight.dart';
import 'package:mornye/widgets/lyric_mark.dart';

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
final _flight = find.byType(CodaLyricFlightView);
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

/// The parts of the player from the lowest to the topmost.
List<String> _parts(WidgetTester tester) => [
  for (final part in tester.widgetList<LayoutId>(find.byType(LayoutId)))
    if ('${part.id}'.startsWith('_StagePart.')) '${part.id}'.split('.').last,
];

void main() {
  setUpCoda();

  for (final MapEntry(key: kind, value: lyrics) in _kinds.entries) {
    testWidgets('$kind lyrics grow out of the small ones and go back', (
      tester,
    ) async {
      await _pump(tester, lyrics: lyrics);
      await _settle(tester);
      await tester.tap(_cover);
      await _settle(tester);
      final before = tester.getRect(_small);
      expect(_flight, findsNothing);

      await tester.tap(_lyricsButton);
      await _partWay(tester);
      final flight = tester.widget<CodaLyricFlightView>(_flight);
      expect(flight.smallInk, isNull);
      // Every line of the large lyrics comes from one of the small ones.
      expect(flight.flight.large.ids, isNotEmpty);
      expect(
        flight.flight.small.ids,
        containsAll(flight.flight.large.ids.whereType<Object>()),
      );
      expect(_flight, paints..paragraph());
      // The words leave over the shrinking cover, and none are there twice.
      final parts = _parts(tester);
      expect(parts.indexOf('flight'), greaterThan(parts.indexOf('artwork')));
      expect(
        _small.hitTestable(),
        findsNothing,
        reason: 'the small lyrics hide on the way',
      );

      await _settle(tester);
      expect(_flight, findsNothing);
      expect(_small, findsNothing);
      expect(_large, findsOneWidget);

      // Back where they came from, and from there to the cover.
      await tester.tap(_corner);
      await _partWay(tester);
      expect(_flight, findsOneWidget);
      await _settle(tester);
      expect(_flight, findsNothing);
      expect(_large, findsNothing);
      expect(tester.getRect(_small), before);
      await tester.tap(_small);
      await _settle(tester);
      expect(_small, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('from the cover the words come from under it', (tester) async {
    await _pump(tester, lyrics: _kinds['timed']);
    await _settle(tester);
    for (final opens in [true, false]) {
      await tester.tap(_lyricsButton);
      await _partWay(tester);
      expect(tester.widget<CodaLyricFlightView>(_flight).smallInk, isNotNull);
      final parts = _parts(tester);
      expect(parts.indexOf('flight'), lessThan(parts.indexOf('artwork')));
      await _settle(tester);
      expect(_flight, findsNothing);
      expect(_small, findsNothing);
      expect(_large, opens ? findsOneWidget : findsNothing);
    }
    expect(_cover, findsOneWidget);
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
    expect(_flight, findsNothing);
    expect(_large, findsNothing);
    expect(_cover, findsOneWidget);

    // Off to the queue instead, which has nothing to do with the words.
    await tester.tap(_lyricsButton);
    await _partWay(tester);
    expect(_flight, findsOneWidget);
    await tester.tap(_queueButton);
    await tester.pump();
    expect(_flight, findsNothing);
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
    await _partWay(tester);
    expect(_flight, findsNothing);
    await _settle(tester);
    await tester.tap(_queueButton);
    await _settle(tester);
    expect(_small, findsNothing);
    expect(_cover.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing flies without motion or without words', (tester) async {
    await _pump(tester, lyrics: _kinds['timed'], disableAnimations: true);
    await tester.pump();
    await tester.tap(_lyricsButton);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(_flight, findsNothing);
    }
    expect(_large, findsOneWidget);

    await _pump(tester, item: codaSong(id: 'bare'));
    await _settle(tester);
    await tester.tap(_lyricsButton);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(_flight, findsNothing);
    }
    await _settle(tester);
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

  test('a mark names its lines by their place among those with words', () {
    LyricWords words(Object? id, String text) => LyricWords(
      id: id,
      text: text,
      style: const TextStyle(),
      align: TextAlign.start,
      direction: TextDirection.ltr,
      scaler: TextScaler.noScaling,
      locale: null,
    );
    Map<Object, String> lines(LyricWords words) => {
      for (final MapEntry(:key, :value) in words.lines.entries)
        key: value.textInside(words.text),
    };
    expect(lines(words(null, 'One \n\n  two\n ')), {0: 'One', 1: 'two'});
    expect(lines(words('a', ' one\n')), {'a': 'one'});
    expect(lines(words('a', ' ')), isEmpty);
  });
}
