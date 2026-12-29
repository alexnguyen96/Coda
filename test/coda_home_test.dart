import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/library_database_models.dart';
import 'package:mornye/models/unified_library_item.dart';
import 'package:mornye/providers/home_top_picks_provider.dart';
import 'package:mornye/providers/library_mixes_provider.dart';
import 'package:mornye/screens/home_tab.dart';
import 'package:mornye/services/library_mixes.dart';
import 'package:mornye/widgets/coda/coda_tone_tile.dart';
import 'package:mornye/widgets/mornye_mix_banner.dart';

import 'support/coda_app.dart';

UnifiedLibraryItem _song(int index, {String? genre, bool explicit = false}) =>
    UnifiedLibraryItem.fromLocalLibrary(
      LocalLibraryItem(
        id: '$index',
        trackName: 'Song $index',
        artistName: 'Artist $index',
        albumName: 'Record $index',
        filePath: '/music/$index.flac',
        scannedAt: DateTime(2026),
        genre: genre,
        releaseDate: genre == null ? null : '2014-09-22',
        explicit: explicit,
      ),
    );

final _songs = [
  _song(0, genre: 'Alternative'),
  _song(1, genre: 'Hip-Hop', explicit: true),
  for (var index = 2; index < 9; index++) _song(index),
];

List<Override> get _home => [
  homeQuickSongsProvider.overrideWith((ref) async => _songs),
  libraryMixesProvider.overrideWith(
    (ref) async => [
      LibraryMixView(
        mix: const LibraryMix(
          kind: LibraryMixKind.genre,
          key: 'Rock',
          label: 'Rock',
          artists: ['Someone'],
          songIds: [],
        ),
        items: _songs.take(3).toList(),
      ),
    ],
  ),
  homeTopPicksProvider.overrideWith((ref) async => const []),
];

final _row = find.byKey(const ValueKey('home-quick-play-row'));

Finder _tile(int index) => find.byKey(ValueKey('home-quick-play-local_$index'));

Future<void> _open(
  WidgetTester tester, {
  Size size = codaPhone,
  double textScale = 1,
  bool paper = false,
}) async {
  await pumpCoda(
    tester,
    size: size,
    textScale: textScale,
    paper: paper,
    overrides: _home,
  );
  await settleCoda(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 1));
}

void main() {
  setUpCoda();

  testWidgets('a featured tile has round corners', (tester) async {
    await _open(tester);
    final clip = tester.widget<ClipRRect>(
      find
          .ancestor(
            of: find.byType(MornyeMixBanner).first,
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    expect(clip.borderRadius, BorderRadius.circular(9));
    await _close(tester);
  });

  testWidgets('Home does not ask for Last.fm', (tester) async {
    await _open(tester);
    await tester.dragFrom(const Offset(195, 500), const Offset(0, -2000));
    await settleCoda(tester);
    expect(find.text('Edit Home'), findsOneWidget);
    expect(find.textContaining('Last.fm'), findsNothing);
    await _close(tester);
  });

  testWidgets('Quick play is one line that goes on under a swipe', (
    tester,
  ) async {
    await _open(tester);
    await tester.ensureVisible(_row);
    await settleCoda(tester);
    final row = tester.getRect(_row);
    expect(row.left, 0);
    expect(row.width, codaPhone.width);

    // Side by side without a gap, smaller than half a page.
    final first = tester.getRect(_tile(0));
    final second = tester.getRect(_tile(1));
    expect(first.left, 0);
    expect(second.left, first.right);
    expect(second.top, first.top);
    expect(first.width, lessThan(codaPhone.width / 2.5));
    expect(find.text('Alternative · 2014'), findsOneWidget);
    expect(
      find.descendant(of: _tile(1), matching: find.byIcon(Icons.explicit)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _tile(0), matching: find.byIcon(Icons.explicit)),
      findsNothing,
    );

    expect(_tile(8), findsNothing);
    await tester.drag(_row, const Offset(-900, 0));
    await settleCoda(tester);
    expect(_tile(8), findsOneWidget);
    expect(tester.getRect(_tile(8)).right, codaPhone.width);
    expect(tester.takeException(), isNull);
    await _close(tester);
  });

  testWidgets('a tap on the song on air pauses it', (tester) async {
    final controller = CodaTestController();
    await pumpCoda(
      tester,
      controller: controller,
      playing: true,
      item: codaSong(id: 'local_0', extras: {'source': '/music/0.flac'}),
      overrides: _home,
    );
    await settleCoda(tester);
    await tester.ensureVisible(_row);
    await settleCoda(tester);
    expect(
      find.descendant(of: _tile(0), matching: find.byIcon(Icons.pause_rounded)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _tile(1),
        matching: find.byIcon(Icons.play_arrow_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(_tile(0));
    expect(controller.calls, ['toggle']);
    await _close(tester);
  });

  for (final (name, size, scale, paper) in [
    ('a small paper screen', codaKompakt, 1.0, true),
    ('large type', codaKompakt, 2.0, false),
  ]) {
    testWidgets('Quick play fits $name', (tester) async {
      await _open(tester, size: size, textScale: scale, paper: paper);
      await tester.ensureVisible(_row);
      await settleCoda(tester);
      expect(find.byType(CodaToneTile), findsWidgets);
      expect(tester.takeException(), isNull);
      await _close(tester);
    });
  }
}
