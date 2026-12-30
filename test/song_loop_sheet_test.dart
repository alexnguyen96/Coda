import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/player_kinds/player_kind_state.dart';
import 'package:mornye/widgets/song_loop_sheet.dart';

const _song = MediaItem(id: 'song', title: 'Song', artist: 'Artist');
const _station = MediaItem(
  id: 'radio:station',
  title: 'Example FM',
  extras: {'kind': 'radio', 'collectionId': 'station'},
);

class _Player extends MusicPlayerController {
  final calls = <(String, Duration?)>[];

  @override
  Future<void> setLoopStart([Duration? at]) async => calls.add(('start', at));

  @override
  Future<void> setLoopEnd([Duration? at]) async => calls.add(('end', at));

  @override
  void clearLoop() => calls.add(('clear', null));
}

Future<void> _pump(
  WidgetTester tester, {
  required _Player player,
  SongLoop? loop,
  bool mornye = false,
  MediaItem item = _song,
  void Function(WidgetRef ref)? onBuild,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(item),
        ),
        musicPlayerControllerProvider.overrideWithValue(player),
        playerLoopProvider.overrideWithValue(loop),
      ],
      child: MaterialApp(
        theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) {
              ref.watch(currentMediaItemProvider);
              onBuild?.call(ref);
              return TextButton(
                onPressed: () => showSongLoopSheet(context),
                child: const Text('open'),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Finder _button(String name) => find.byKey(ValueKey('song-loop-$name'));

void main() {
  test('times show tenths of a second', () {
    expect(songLoopTime(const Duration(milliseconds: 62540)), '1:02.5');
    expect(songLoopTime(const Duration(milliseconds: 59960)), '1:00.0');
    expect(songLoopTime(const Duration(minutes: 61)), '61:00.0');
    expect(songLoopSummary(null), isNull);
    expect(songLoopSummary(const SongLoop(start: Duration.zero)), isNull);
    expect(
      songLoopSummary(
        const SongLoop(start: Duration.zero, end: Duration(seconds: 9)),
      ),
      '0:00.0 – 0:09.0',
    );
  });

  for (final mornye in [false, true]) {
    testWidgets('sets, moves and clears the points (mornye: $mornye)', (
      tester,
    ) async {
      final player = _Player();
      await _pump(
        tester,
        player: player,
        mornye: mornye,
        loop: const SongLoop(
          start: Duration(seconds: 10),
          end: Duration(seconds: 14),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('0:10.0'), findsOne);
      expect(find.text('0:14.0'), findsOne);

      for (final name in [
        'start-set',
        'end-set',
        'start-earlier',
        'end-later',
        'clear',
      ]) {
        await tester.tap(_button(name));
        await tester.pumpAndSettle();
      }
      expect(player.calls, [
        ('start', null),
        ('end', null),
        ('start', const Duration(milliseconds: 9900)),
        ('end', const Duration(milliseconds: 14100)),
        ('clear', null),
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('without points only Set does something', (tester) async {
    final player = _Player();
    await _pump(tester, player: player);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Not set'), findsNWidgets(2));
    for (final name in ['start-earlier', 'end-later', 'clear']) {
      await tester.tap(_button(name));
      await tester.pumpAndSettle();
    }
    expect(player.calls, isEmpty);
    await tester.tap(_button('start-set'));
    expect(player.calls, [('start', null)]);
  });

  testWidgets('a song can repeat a part, a station cannot', (tester) async {
    bool? offered;
    void look(WidgetRef ref) => offered = canLoop(ref);
    await _pump(tester, player: _Player(), onBuild: look);
    expect(offered, isTrue);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, player: _Player(), item: _station, onBuild: look);
    expect(offered, isFalse);
  });
}
