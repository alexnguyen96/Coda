import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/song_length.dart';
import 'package:mornye/widgets/track_card.dart';

void main() {
  for (final mornye in [false, true]) {
    for (final direction in TextDirection.values) {
      testWidgets('the lengths of a list end in one line before the menu '
          '(Mornye: $mornye, ${direction.name})', (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: mornye
                  ? MornyeTheme.build(Brightness.dark)
                  : AppTheme.dark(),
              home: Directionality(
                textDirection: direction,
                child: Scaffold(
                  body: Column(
                    children: [
                      for (final (title, length, action) in [
                        ('Short', '3:07', false),
                        ('A much longer song title that is cut', '12:34', true),
                        ('With a button', '0:41', true),
                      ])
                        TrackCard(
                          leading: const Text('1'),
                          title: title,
                          durationLabel: length,
                          action: action
                              ? const SizedBox.square(dimension: 40)
                              : null,
                          trailing: const SizedBox(
                            key: ValueKey('menu'),
                            width: 40,
                            height: 40,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final ltr = direction == TextDirection.ltr;
        double end(Finder finder) =>
            ltr ? tester.getTopRight(finder).dx : tester.getTopLeft(finder).dx;
        final ends = {
          for (final length in ['3:07', '12:34', '0:41'])
            end(find.text(length)).round(),
        };
        expect(ends, hasLength(1));
        final menu = find.byKey(const ValueKey('menu')).first;
        final start = ltr
            ? tester.getTopLeft(menu).dx
            : tester.getTopRight(menu).dx;
        expect((start - ends.single).abs(), lessThan(16));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a song of unknown length leaves the place empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Row(children: [SongLength.seconds(null), SongLength.seconds(0)]),
      ),
    );
    expect(find.byType(Text), findsNothing);
    expect(tester.getSize(find.byType(SongLength).first).width, 0);
  });
}
