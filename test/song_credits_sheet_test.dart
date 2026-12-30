import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/song_credits_provider.dart';
import 'package:mornye/services/podcasts/podcast_directory.dart';
import 'package:mornye/services/song_credits.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/song_credits_sheet.dart';

class _Finder extends SongCreditsFinder {
  final answers = <Completer<SongCredits>>[];

  @override
  Future<SongCredits> find(CreditedSong song) {
    answers.add(Completer());
    return answers.last.future;
  }
}

void main() {
  for (final mornye in [false, true]) {
    testWidgets('shows the people, after another try (Mornye: $mornye)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final finder = _Finder();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [songCreditsFinderProvider.overrideWithValue(finder)],
          child: MaterialApp(
            theme: mornye
                ? MornyeTheme.build(Brightness.dark)
                : AppTheme.light(),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSongCredits(context, (
                  title: 'Glass Harbor',
                  artist: 'Nova Lane',
                  isrc: '',
                  seconds: 200,
                  composer: '',
                )),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        // The sheet grows and shrinks with what it shows.
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await tester.tap(find.text('open'));
      await settle();
      expect(find.text('Credits'), findsOneWidget);
      finder.answers.single.completeError(
        const PodcastDirectoryException(PodcastDirectoryError.network),
      );
      await settle();
      expect(find.textContaining('Could not load'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await settle();
      finder.answers.last.complete(
        const SongCredits(
          recording: 'x',
          groups: {
            CreditGroup.performed: [
              CreditedPerson('Nova Lane', ['lead vocals', 'piano']),
            ],
            CreditGroup.written: [CreditedPerson('Sam Ode', [])],
          },
        ),
      );
      await settle();
      expect(find.text('Lead vocals, piano'), findsOneWidget);
      expect(find.text('Sam Ode'), findsOneWidget);
      expect(find.text('Open at MusicBrainz'), findsOneWidget);
      expect(find.textContaining('Nobody has added'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
