import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/free_audiobooks_provider.dart';
import 'package:mornye/providers/podcast_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/audiobooks/free_audiobooks_screen.dart';
import 'package:mornye/screens/podcasts/podcast_show_screen.dart';
import 'package:mornye/services/audiobooks/free_audiobooks.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/podcasts/podcast_show_tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixed_settings.dart';

class _Books extends FreeAudiobooks {
  final asked = <(String, String?)>[];

  @override
  Future<List<FreeAudiobook>> find({String term = '', String? language}) async {
    asked.add((term, language));
    if (term == 'nothing') return const [];
    return [
      FreeAudiobook(
        id: 'a',
        title: term.isEmpty ? 'Popular Book' : 'Found Book',
        author: 'Example Author',
        length: '3:20:00',
      ),
    ];
  }

  @override
  Future<String?> feedOf(FreeAudiobook book) async =>
      book.title == 'Popular Book' ? null : 'https://librivox.org/rss/9';
}

class _Podcasts extends PodcastsNotifier {
  static const _own = PodcastShow(
    id: 'own',
    feedUrl: 'https://librivox.org/rss/3',
    title: 'My Book',
  );
  static const _other = PodcastShow(
    id: 'other',
    feedUrl: 'https://example.invalid/rss',
    title: 'Some Podcast',
  );

  @override
  PodcastsState build() => const PodcastsState(
    isLoaded: true,
    shows: [
      PodcastShowSummary(show: _own, episodes: 3),
      PodcastShowSummary(show: _other, episodes: 3),
    ],
  );
}

void main() {
  for (final mornye in [false, true]) {
    testWidgets('lists, finds and opens free books (Mornye: $mornye)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(412, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final books = _Books();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(
              () => FixedSettingsNotifier(
                const AppSettings(localLibraryEnabled: false),
              ),
            ),
            freeAudiobooksProvider.overrideWithValue(books),
            podcastsProvider.overrideWith(_Podcasts.new),
            podcastPreviewProvider.overrideWith(
              (ref, url) => Future.error(Exception(url)),
            ),
          ],
          child: MaterialApp(
            theme: mornye
                ? MornyeTheme.build(Brightness.dark)
                : AppTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const FreeAudiobooksScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(books.asked, [('', 'en')]);
      expect(find.text('Popular Book'), findsOneWidget);
      expect(find.text('Example Author · 3:20:00'), findsOneWidget);
      // The books the listener follows, without the podcasts.
      expect(find.text('My Book'), findsOneWidget);
      expect(find.text('Some Podcast'), findsNothing);

      // One the catalogue does not list says so and stays here.
      await tester.tap(find.text('Popular Book'));
      await tester.pumpAndSettle();
      expect(
        find.text("This book's chapters could not be found."),
        findsOneWidget,
      );
      expect(find.byType(PodcastShowScreen), findsNothing);

      await tester.enterText(find.byType(EditableText), 'glass');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(books.asked.last, ('glass', 'en'));
      expect(find.text('My Book'), findsNothing);
      await tester.tap(find.byType(PodcastShowRow));
      await tester.pumpAndSettle();
      expect(
        tester.widget<PodcastShowScreen>(find.byType(PodcastShowScreen)),
        isA<PodcastShowScreen>()
            .having((page) => page.feedUrl, 'feed', contains('/rss/9'))
            .having((page) => page.known?.title, 'title', 'Found Book'),
      );
      // The show page waits this long for the colours of a cover.
      await tester.pump(const Duration(seconds: 6));
    });
  }

  test('starts in a language that has books, and keeps the choice', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(freeAudiobookLanguageProvider), 'en');
    container.read(freeAudiobookLanguageProvider.notifier).choose('');
    expect(container.read(freeAudiobookLanguageProvider), '');
  });
}
