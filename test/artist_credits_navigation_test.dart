import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/theme/mornye_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final mornye in [false, true]) {
    testWidgets('artist picker offers each featured credit ($mornye)', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: mornye ? MornyeTheme.build(Brightness.dark) : ThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => navigateToArtistCredits(
                    context,
                    artistNames: 'First Artist featured Second Artist',
                  ),
                  child: const Text('Artists'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Artists'));
      await tester.pumpAndSettle();
      expect(find.text('First Artist'), findsOneWidget);
      expect(find.text('Second Artist'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('a place in the credit names one artist', () {
    const credit = 'First Artist featured Second Artist';
    expect(artistNamedAt(0, credit), 'First Artist');
    expect(artistNamedAt(12, credit), 'First Artist');
    expect(artistNamedAt(credit.indexOf('Second'), credit), 'Second Artist');
    expect(artistNamedAt(credit.length, credit), 'Second Artist');
    expect(artistNamedAt(3, 'Ann, Anna, Annabel'), 'Ann');
    expect(artistNamedAt(6, 'Ann, Anna, Annabel'), 'Anna');
    expect(artistNamedAt(12, 'Ann, Anna, Annabel'), 'Annabel');
  });

  testWidgets('a place in the credit asks nothing', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => navigateToArtistCredits(
                  context,
                  artistNames: 'First Artist featured Second Artist',
                  place: 0,
                ),
                child: const Text('Artists'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Artists'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Second Artist'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
