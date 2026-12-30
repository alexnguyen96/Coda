import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/hidden_songs_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/settings/hidden_songs_page.dart';
import 'package:mornye/services/hidden_songs.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/hidden_song.dart';

const _song = HiddenSong(title: 'Two', artist: 'Artist');

class _Player extends MusicPlayerController {
  final hidden = <HiddenSong>[];

  @override
  Future<void> songHidden(HiddenSong song) async => hidden.add(song);
}

Future<void> _pump(
  WidgetTester tester, {
  required HiddenSongStore store,
  required Widget home,
  _Player? player,
  bool mornye = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        hiddenSongStoreProvider.overrideWithValue(store),
        musicPlayerControllerProvider.overrideWithValue(player ?? _Player()),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(null),
        ),
      ],
      child: MaterialApp(
        theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

HiddenSongStore _store() =>
    HiddenSongStore(read: () async => null, write: (_) async {});

void main() {
  for (final mornye in [false, true]) {
    testWidgets('lists the hidden songs and shows them again ($mornye)', (
      tester,
    ) async {
      final store = _store();
      await store.hide(_song);
      await store.hide(const HiddenSong(title: 'Three', artist: 'Artist'));
      await _pump(
        tester,
        store: store,
        home: const HiddenSongsPage(),
        mornye: mornye,
      );
      expect(find.text('Two'), findsOne);
      expect(find.text('Three'), findsOne);

      await tester.tap(find.byTooltip('Show Song Again').first);
      await tester.pumpAndSettle();
      expect(find.text('Three'), findsNothing);
      await tester.tap(find.byTooltip('Show Song Again'));
      await tester.pumpAndSettle();
      expect(find.text('No hidden songs'), findsOne);
      expect(store.length, 0);
    });
  }

  testWidgets('a hidden song is pale, and Undo takes it back', (tester) async {
    final store = _store();
    final player = _Player();
    await _pump(
      tester,
      store: store,
      player: player,
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => HiddenSongFade(
            title: 'Two',
            artist: 'Artist',
            child: TextButton(
              onPressed: () => toggleSongHidden(context, ref, _song),
              child: const Text('row'),
            ),
          ),
        ),
      ),
    );
    double opacity() => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byType(HiddenSongFade),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    expect(opacity(), 1);

    await tester.tap(find.text('row'));
    await tester.pumpAndSettle();
    expect(opacity(), lessThan(1));
    expect(player.hidden, [_song]);
    expect(find.text('Two is hidden'), findsOne);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(opacity(), 1);

    // The same action shows a hidden song again, without touching the queue.
    await store.hide(_song);
    await tester.pumpAndSettle();
    await tester.tap(find.text('row'));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(player.hidden, hasLength(1));
  });

  test('only a cover from the internet is kept', () {
    HiddenSong of(String? cover) => playingSongToHide(
      MediaItem(
        id: 'two',
        title: 'Two',
        artist: 'Artist',
        artUri: cover == null ? null : Uri.parse(cover),
      ),
    );
    expect(of('https://example.invalid/a.jpg').cover, isNotNull);
    expect(of('file:///covers/a.jpg').cover, isNull);
    expect(of(null).cover, isNull);
  });
}
