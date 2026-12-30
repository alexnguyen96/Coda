import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_meaning_provider.dart';
import 'package:mornye/services/genius.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/song_meaning_sheet.dart';

class _Keys implements LyricsAiKeyStore {
  _Keys(this.keys);
  final Map<String, String> keys;

  @override
  Future<String?> read(String provider) async => keys[provider];
  @override
  Future<void> write(String provider, String key) async => keys[provider] = key;
  @override
  Future<void> delete(String provider) async => keys.remove(provider);
}

class _Genius extends Genius {
  final keys = <String>[];
  Object answer = SongMeaning();

  @override
  Future<SongMeaning> find({
    required String title,
    required String artist,
    required String key,
  }) async {
    keys.add(key);
    return answer is SongMeaning ? answer as SongMeaning : throw answer;
  }
}

class _Settings extends SettingsNotifier {
  @override
  AppSettings build() => const AppSettings(lyricsTranslationLanguage: 'de');
}

const _note = MeaningNote(words: 'Boats of glass', text: 'They are fragile.');
final _meaning = SongMeaning(
  about: 'A song about the harbor where they were born.',
  notes: const [
    MeaningNote(words: 'The bay is deep', text: 'It is about their past.'),
    _note,
  ],
  page: Uri.https('genius.com', '/song'),
);

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    required _Genius genius,
    required Map<String, String> keys,
    bool mornye = false,
    MeaningNote? note,
    VoidCallback? onShare,
  }) async {
    tester.view.physicalSize = const Size(430, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          geniusProvider.overrideWithValue(genius),
          lyricsAiKeyStoreProvider.overrideWithValue(_Keys(keys)),
          settingsProvider.overrideWith(_Settings.new),
          lyricsAiHttpClientProvider.overrideWithValue(
            () => MockClient((request) async {
              // Whatever is asked, the answer is each line in capitals.
              final messages =
                  (jsonDecode(request.body) as Map)['messages'] as List;
              final asked = jsonDecode(
                (messages.last as Map)['content'] as String,
              );
              final lines = [
                for (final line in (asked as List).cast<Map<String, Object?>>())
                  {...line, 'text': (line['text']! as String).toUpperCase()},
              ];
              return http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'finish_reason': 'stop',
                      'message': {
                        'content': jsonEncode({'lines': lines}),
                      },
                    },
                  ],
                }),
                200,
              );
            }),
          ),
        ],
        child: MaterialApp(
          theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.light(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSongMeaning(
                context,
                (title: 'Glass Harbor', artist: 'Nova Lane'),
                note: note,
                onShare: onShare,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  testWidgets('without a key it asks for one and goes on', (tester) async {
    final genius = _Genius()..answer = _meaning;
    final keys = <String, String>{};
    await open(tester, genius: genius, keys: keys);
    expect(find.textContaining('a key of your own'), findsOneWidget);
    expect(genius.keys, isEmpty);
    await tester.tap(find.text('Genius key'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), ' example-key ');
    await settle(tester);
    await tester.tap(find.text('Save').last);
    await settle(tester);
    expect(keys, {'genius': 'example-key'});
    expect(genius.keys, ['example-key']);
    expect(find.text(_meaning.about), findsOneWidget);
    expect(find.text('They are fragile.'), findsOneWidget);
  });

  for (final mornye in [false, true]) {
    testWidgets('a held line comes first and can be shared ($mornye)', (
      tester,
    ) async {
      var shared = 0;
      await open(
        tester,
        genius: _Genius()..answer = _meaning,
        keys: {'genius': 'example-key'},
        mornye: mornye,
        note: _note,
        onShare: () => shared++,
      );
      expect(find.text('They are fragile.'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Boats of glass')).dy,
        lessThan(tester.getTopLeft(find.text(_meaning.about)).dy),
      );
      await tester.tap(find.text('Share lyrics'));
      await settle(tester);
      expect(shared, 1);
      expect(find.text(_meaning.about), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('it is translated and back', (tester) async {
    await open(
      tester,
      genius: _Genius()..answer = _meaning,
      keys: {'genius': 'example-key', 'openai': 'another'},
    );
    await tester.tap(find.text('Translate'));
    // The reply is read on another isolate.
    final done = find.text(_meaning.about.toUpperCase());
    for (var i = 0; i < 100 && done.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done, findsOneWidget);
    expect(find.text('THEY ARE FRAGILE.'), findsOneWidget);
    // The words of the song stay as they are sung.
    expect(find.text('Boats of glass'), findsOneWidget);
    await tester.tap(find.text('Show original'));
    await settle(tester);
    expect(find.text('They are fragile.'), findsOneWidget);
  });

  testWidgets('a refused key can be changed', (tester) async {
    final genius = _Genius()..answer = const GeniusException(GeniusFailure.key);
    await open(tester, genius: genius, keys: {'genius': 'old'});
    expect(find.textContaining('does not accept'), findsOneWidget);
    expect(find.text('Genius key'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });
}
