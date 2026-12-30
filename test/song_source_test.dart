import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/providers/song_source_provider.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/widgets/mornye_player_actions_sheet.dart';
import 'package:mornye/widgets/playback_source_label.dart';
import 'package:mornye/widgets/song_source_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/coda_app.dart';

Extension _extension(String id, String name) => Extension(
  id: id,
  name: id,
  displayName: name,
  version: '1.0.0',
  description: '',
  enabled: true,
  status: 'loaded',
  hasDownloadProvider: true,
  capabilities: const {'streaming': true},
);

final _media = PlayableMedia.streamedFromTrack(
  const Track(
    id: 'song-1',
    source: 'example-a',
    name: 'Example Song',
    artistName: 'Ann',
    albumName: 'Blue',
    duration: 200,
  ),
);

/// The song as it plays from the second of two extensions.
MediaItem _playing() {
  final item = _media.toMediaItem();
  return item.copyWith(
    extras: {
      ...?item.extras,
      SongStreamInfo.key: const SongStreamInfo(
        provider: 'example-b',
        providerName: 'Second',
        attempts: [SongStreamAttempt('example-a', 'not_found')],
      ).toJson(),
    },
  );
}

class _Controller extends CodaTestController {
  @override
  Future<void> reloadSong() async => calls.add('reload');
}

void main() {
  setUpCoda();
  final two = [
    _extension('example-a', 'First'),
    _extension('example-b', 'Second'),
  ];

  test(
    'the source chosen for a song is kept, and goes with a backup',
    () async {
      final first = ProviderContainer();
      addTearDown(first.dispose);
      final sources = first.read(songSourcesProvider.notifier);
      expect(await sources.chosenFor(_media.source), isNull);
      await sources.choose(_media.source, 'example-b');
      await sources.choose('other', 'example-a');
      await sources.choose('other', null);

      final second = ProviderContainer();
      addTearDown(second.dispose);
      final kept = second.read(songSourcesProvider.notifier);
      expect(await kept.chosenFor(_media.source), 'example-b');
      expect(await kept.chosenFor('other'), isNull);

      await kept.restoreFromBackup('{');
      expect(await kept.chosenFor(_media.source), 'example-b');
      await kept.restoreFromBackup('{"${_media.source}":"example-a","x":1}');
      expect(second.read(songSourcesProvider), {_media.source: 'example-a'});
    },
  );

  test('a damaged choice counts as none', () async {
    SharedPreferences.setMockInitialValues({
      SongSourcesNotifier.prefsKey: '[1',
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(
      await container.read(songSourcesProvider.notifier).chosenFor('song'),
      isNull,
    );
  });

  testWidgets('the sheet says what each source had, and plays from another', (
    tester,
  ) async {
    final controller = _Controller();
    await pumpCoda(
      tester,
      searchWith: two,
      controller: controller,
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => Column(
            children: [
              PlaybackSourceLabel(item: _playing()),
              TextButton(
                onPressed: () => showSongSourceSheet(context, ref, _playing()),
                child: const Text('Open'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Streaming from Second'), findsOneWidget);
    await tester.tap(find.text('Open'));
    await settleCoda(tester);
    expect(find.text('Automatic'), findsOneWidget);
    expect(find.text('Does not have this song'), findsOneWidget);
    expect(find.text('Playing now'), findsOneWidget);

    await tester.tap(find.text('First'));
    await settleCoda(tester);
    expect(find.text('Automatic'), findsNothing);
    expect(controller.calls, ['reload']);
    final container = ProviderScope.containerOf(
      tester.element(find.text('Open')),
    );
    expect(container.read(songSourcesProvider), {_media.source: 'example-a'});

    // Where it plays from already needs no new start.
    await tester.tap(find.text('Open'));
    await settleCoda(tester);
    await tester.tap(find.text('Second').last);
    await settleCoda(tester);
    expect(controller.calls, ['reload']);
  });

  testWidgets('an account songs play with is a source too', (tester) async {
    late WidgetRef ref;
    await pumpCoda(
      tester,
      searchWith: [two.first],
      controller: _Controller(),
      overrides: [
        songAccountsProvider.overrideWithValue([
          SpotifySongs(
            samples: false,
            talk: <T>(_) =>
                throw const ServiceException(ServiceProblem.signedOut),
          ),
        ]),
      ],
      home: Scaffold(
        body: Consumer(
          builder: (context, given, _) {
            ref = given;
            return TextButton(
              onPressed: () => showSongSourceSheet(context, ref, _playing()),
              child: const Text('Open'),
            );
          },
        ),
      ),
    );
    expect(canChangeSongSource(ref), isTrue);
    await tester.tap(find.text('Open'));
    await settleCoda(tester);
    expect(find.text('First'), findsOneWidget);
    await tester.tap(find.text('Spotify Premium'));
    await settleCoda(tester);
    expect(ref.read(songSourcesProvider), {
      _media.source: SpotifySongs.accountId,
    });
  });

  for (final streams in [true, false]) {
    testWidgets('the player menu fits a song that '
        '${streams ? 'streams' : 'has a file'}', (tester) async {
      await pumpCoda(
        tester,
        searchWith: two,
        size: const Size(390, 1400),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MornyePlayerActionsSheet(
              mediaItem: streams ? _playing() : codaSong(),
            ),
          ),
        ),
      );
      final here = streams ? findsOneWidget : findsNothing;
      final gone = streams ? findsNothing : findsOneWidget;
      expect(find.text('Download'), here);
      expect(find.text('Source'), here);
      expect(find.text('Second'), here);
      expect(find.text('Open in external player'), gone);
    });
  }
}
