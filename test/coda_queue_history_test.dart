import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/services/remote_playback.dart';

import 'support/coda_app.dart';

final _queueButton = find.byKey(const ValueKey('coda-player-queue'));
final _list = find.byKey(const PageStorageKey('mornye-player-queue'));
final _clear = find.byKey(const ValueKey('queue-history-clear'));

List<MediaItem> _songs(String name, int count) => [
  for (var i = 1; i <= count; i++) codaSong(id: '$name$i', title: '$name $i'),
];

/// The songs shown, from the top down.
List<String> _shown(WidgetTester tester) {
  final area = tester.getRect(_list);
  final rows = {
    for (final row in tester.widgetList<ListTile>(
      find.descendant(of: _list, matching: find.byType(ListTile)),
    ))
      (row.title! as Text).data!: tester
          .getCenter(find.widgetWithText(ListTile, (row.title! as Text).data!))
          .dy,
  }..removeWhere((_, y) => y < area.top || y > area.bottom);
  return rows.keys.toList()..sort((a, b) => rows[a]!.compareTo(rows[b]!));
}

class _Player extends CodaTestController {
  @override
  Future<void> playSongBefore(MediaItem item, int index) async =>
      calls.add('again ${item.title} $index');

  @override
  Future<void> jumpTo(int index) async => calls.add('jump $index');

  @override
  void clearHistory() => calls.add('clear');
}

class _Remote extends Fake implements RemotePlayback {
  @override
  String get name => 'Speaker';
}

void main() {
  setUpCoda();

  /// Opens the queue; the result replaces the songs heard before.
  Future<void Function(List<MediaItem>)> open(
    WidgetTester tester, {
    required List<MediaItem> before,
    int next = 12,
    bool paper = false,
    CodaTestController? controller,
    List<Override> overrides = const [],
  }) async {
    final songs = StreamController<List<MediaItem>>();
    addTearDown(songs.close);
    final stream = StreamProvider<List<MediaItem>>((ref) => songs.stream);
    songs.add(before);
    final current = codaSong();
    await pumpCoda(
      tester,
      home: const NowPlayingScreen(),
      playerOpen: true,
      size: paper ? codaKompakt : codaPhone,
      paper: paper,
      item: current,
      queue: [current, ..._songs('Next', next)],
      controller: controller,
      overrides: [
        songsBeforeProvider.overrideWith(
          (ref) => ref.watch(stream).value ?? const [],
        ),
        ...overrides,
      ],
    );
    await tester.tap(_queueButton);
    await settleCoda(tester);
    return songs.add;
  }

  for (final paper in [false, true]) {
    testWidgets('a pull shows what was heard over the next song'
        '${paper ? ' on paper' : ''}', (tester) async {
      final player = _Player();
      await open(
        tester,
        before: _songs('Heard', 9),
        paper: paper,
        controller: player,
      );
      // At rest it opens at the next song, without a word about the rest.
      expect(_shown(tester).first, 'Next 1');
      expect(find.text('History'), findsNothing);
      expect(find.byKey(const ValueKey('queue-more')), findsOneWidget);

      await tester.drag(_list, const Offset(0, 130));
      await settleCoda(tester);
      final shown = _shown(tester);
      final at = shown.indexOf('Next 1');
      expect(at, greaterThan(0));
      expect(shown[at - 1], 'Heard 9');
      expect(find.text('History'), findsOneWidget);
      // The row of the queue's own buttons stays over it.
      expect(find.byKey(const ValueKey('queue-more')), findsOneWidget);

      await tester.tap(find.text('Heard 9'));
      expect(player.calls, ['again Heard 9 8']);
      await tester.tap(find.text('Next 1'));
      expect(player.calls.last, 'jump 1');
      await tester.tap(_clear);
      expect(player.calls.last, 'clear');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('it ends at the oldest song, clear of the heading', (
    tester,
  ) async {
    await open(tester, before: _songs('Heard', 40));
    for (var i = 0; i < 8; i++) {
      await tester.drag(_list, const Offset(0, 500));
      await settleCoda(tester);
    }
    expect(_shown(tester).take(3), ['Heard 1', 'Heard 2', 'Heard 3']);
    expect(
      tester.getRect(find.widgetWithText(ListTile, 'Heard 1')).top,
      greaterThanOrEqualTo(tester.getRect(_clear).bottom - 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('an emptied history leaves the next songs', (tester) async {
    final replace = await open(tester, before: _songs('Heard', 9));
    await tester.drag(_list, const Offset(0, 300));
    await settleCoda(tester);
    replace(const []);
    await settleCoda(tester, 60);
    expect(_shown(tester).first, 'Next 1');
    expect(find.text('History'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the last song of a queue still has its history', (tester) async {
    await open(tester, before: _songs('Heard', 3), next: 0);
    await tester.drag(_list, const Offset(0, 130));
    await settleCoda(tester);
    expect(_shown(tester).last, 'Heard 3');
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a history the list does not move', (tester) async {
    await open(tester, before: const []);
    await tester.drag(_list, const Offset(0, 200));
    await settleCoda(tester, 60);
    expect(_shown(tester).first, 'Next 1');
    expect(find.text('History'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('another device keeps its history to itself', (tester) async {
    await open(
      tester,
      before: _songs('Heard', 9),
      overrides: [activeRemotePlaybackProvider.overrideWithValue(_Remote())],
    );
    await tester.drag(_list, const Offset(0, 130));
    await settleCoda(tester);
    expect(find.text('History'), findsOneWidget);
    expect(_clear, findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('another device\'s songs before the current one stand for it', () async {
    final queue = _songs('Song', 4);
    final container = ProviderContainer(
      overrides: [
        activeRemotePlaybackProvider.overrideWithValue(_Remote()),
        playQueueProvider.overrideWith((ref) => Stream.value(queue)),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(queue[2]),
        ),
        playbackStateProvider.overrideWith(
          (ref) => Stream.value(PlaybackState(queueIndex: 2)),
        ),
      ],
    );
    addTearDown(container.dispose);
    final songs = container.listen(songsBeforeProvider, (_, _) {});
    await container.read(playQueueProvider.future);
    await container.read(currentMediaItemProvider.future);
    await container.read(playbackStateProvider.future);
    expect(songs.read(), queue.take(2));
  });
}
