import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/episode_part.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/media_skips.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/podcasts/sponsor_segments.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_episodes.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/utils/request_pace.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/playback_feedback.dart';

import 'support/music_player_automix_harness.dart';

const _episode = PlayableMedia(
  id: 'episode:0123456789abcdef:0123456789abcdef',
  kind: MediaKind.episode,
  collectionId: 'podcast:0123456789abcdef',
  source: '/music/episode.mp3',
  title: 'The Harbor, Part 1',
  artist: 'Sea Stories',
  album: 'Sea Stories',
  duration: Duration(minutes: 1),
);

MediaSkip _skip(int start, int end, {String id = 'a'}) => MediaSkip(
  id: id,
  start: Duration(seconds: start),
  end: Duration(seconds: end),
  part: EpisodePart.sponsor,
);

SponsorSegment _segment(
  double start,
  double end, {
  String category = 'sponsor',
  double? of = 600,
  String id = 'a',
}) => (
  id: id,
  category: category,
  start: Duration(milliseconds: (start * 1000).round()),
  end: Duration(milliseconds: (end * 1000).round()),
  of: of == null ? null : Duration(milliseconds: (of * 1000).round()),
);

void main() {
  group('The marked parts', () {
    const length = Duration(minutes: 10);
    List<(int, int)> usable(
      List<SponsorSegment> segments, [
      Set<EpisodePart> parts = const {EpisodePart.sponsor},
    ]) => [
      for (final skip in SponsorSegments.usable(
        segments,
        length: length,
        parts: parts,
      ))
        (skip.start.inSeconds, skip.end.inSeconds),
    ];

    test('are of the chosen kinds, in order, and one where they touch', () {
      final segments = [
        _segment(300, 360, id: 'c'),
        _segment(0, 30, category: 'intro', id: 'a'),
        _segment(30.5, 90, id: 'b'),
        _segment(599, 700, category: 'outro', id: 'd'),
        _segment(100, 100.4, id: 'short'),
        _segment(200, 210, category: 'filler', id: 'unknown'),
      ];
      expect(usable(segments), [(30, 90), (300, 360)]);
      expect(usable(segments, {EpisodePart.sponsor, EpisodePart.introOutro}), [
        (0, 90),
        (300, 360),
        (599, 600),
      ]);
      expect(usable(segments, {EpisodePart.reminder}), isEmpty);
    });

    test('are left out where the copy is of another length', () {
      expect(usable([_segment(10, 20, of: 604)]), isEmpty);
      expect(usable([_segment(10, 20, of: 602.5)]), [(10, 20)]);
      expect(usable([_segment(10, 20, of: null)]), [(10, 20)]);
    });

    test('are asked for without naming the episode, and once', () async {
      final asked = <Uri>[];
      var searches = 0;
      const id = '0zOR20xq2zFbCdVnQqimWO';
      final segments = SponsorSegments(
        client: MockClient((request) async {
          asked.add(request.url);
          return http.Response(
            jsonEncode([
              {
                'videoID': 'someone-elses',
                'segments': [
                  {
                    'category': 'sponsor',
                    'actionType': 'skip',
                    'segment': [1, 50],
                    'UUID': 'x',
                  },
                ],
              },
              {
                'videoID': id,
                'segments': [
                  {
                    'category': 'sponsor',
                    'actionType': 'skip',
                    'segment': [0, 66],
                    'UUID': 'y',
                    'videoDuration': 600.4,
                  },
                  {
                    'category': 'sponsor',
                    'actionType': 'full',
                    'segment': [0, 0],
                  },
                ],
              },
            ]),
            200,
          );
        }),
      );
      Future<List<MediaSkip>?> find() => segments.find(
        _episode,
        length: length,
        parts: {EpisodePart.sponsor},
        episodeId: ({required title, required show, required length}) async {
          searches++;
          expect((title, show), ('The Harbor, Part 1', 'Sea Stories'));
          return id;
        },
      );
      expect((await find())!.single.end, const Duration(seconds: 66));
      expect((await find())!.single.id, 'y');
      expect(searches, 1);
      expect(asked.single.path, '/api/skipSegments/c5f3');
      expect(asked.single.queryParameters['service'], 'Spotify');
      expect('${asked.single}', isNot(contains(id)));
    });

    test('are none for an unknown episode, and asked again later when the '
        'server fails', () async {
      var status = 404;
      final segments = SponsorSegments(
        client: MockClient((_) async => http.Response('', status)),
      );
      Future<List<MediaSkip>?> find(String? id) => segments.find(
        _episode,
        length: Duration(minutes: id == null ? 9 : id.length),
        parts: {EpisodePart.sponsor},
        episodeId: ({required title, required show, required length}) async =>
            id,
      );
      expect(await find(null), isEmpty);
      expect(await find('a'), isEmpty);
      status = 500;
      expect(await find('bc'), isNull);
      status = 404;
      expect(await find('bc'), isEmpty);
    });
  });

  test('Spotify is asked for the same episode at the same length', () {
    final answer = {
      'episodes': {
        'items': [
          null,
          {'id': 'other', 'name': 'The Harbor, Part 2', 'duration_ms': 600000},
          {'id': 'cut', 'name': 'The Harbor, Part 1', 'duration_ms': 500000},
          {'id': 'it', 'name': 'the harbor – part 1', 'duration_ms': 601000},
        ],
      },
    };
    String? find(String title) => spotifyEpisodeIn(
      answer,
      title: title,
      length: const Duration(minutes: 10),
    );
    expect(find('The Harbor, Part 1'), 'it');
    expect(find('The Harbor'), isNull);
    expect(find('!'), isNull);
    expect(
      spotifyEpisodeSearch('A & B', 'Show').query,
      contains('q=A+%26+B+Show&type=episode'),
    );
  });

  test('either way of signing in to Spotify finds an episode', () async {
    final asked = <http.Request>[];
    ServiceHttp web() => ServiceHttp(
      pace: RequestPace(Duration.zero),
      client: MockClient((request) async {
        asked.add(request);
        return http.Response(
          jsonEncode({
            'episodes': {
              'items': [
                {'id': 'it', 'name': 'Part 1', 'duration_ms': 600000},
              ],
            },
          }),
          200,
        );
      }),
    );
    SpotifyPass pass() => SpotifyPass(
      SpotifySession(
        clientId: 'client',
        access: 'access',
        refresh: 'refresh',
        expires: DateTime.now().add(const Duration(hours: 1)),
      ),
      onSession: (_) async {},
    );
    for (final account in <SpotifyEpisodes>[
      SpotifyClient(pass(), web: web()),
      SpotifyLibraryClient(pass(), web: web()),
    ]) {
      expect(
        await account.findEpisode(
          title: 'Part 1',
          show: 'Sea Stories',
          length: const Duration(minutes: 10),
        ),
        'it',
      );
      expect(asked.last.url, spotifyEpisodeSearch('Part 1', 'Sea Stories'));
      expect(asked.last.headers['authorization'], 'Bearer access');
    }
  });

  group('The player', () {
    setUpMusicPlayerHarness();
    late MusicPlayerRuntime runtime;
    final skipped = <SkippedPart>[];

    void reach(double seconds) =>
        native.positions['music-player'] = (seconds * 1000).round();

    List<int> seeks() => [
      for (final (_, method, args) in native.calls)
        if (method == 'seek') args['position']! as int,
    ];

    Future<void> play(PlayableMedia media) async {
      await handler.setQueueAndPlay([media]);
      await waitUntil(() => handler.mediaItem.value?.duration != null);
    }

    setUp(() {
      skipped.clear();
      runtime = musicPlayerRuntime;
      final listening = runtime.skippedParts.listen(skipped.add);
      addTearDown(listening.cancel);
      addTearDown(() => MediaSkips.instance.loader = null);
    });

    test('jumps over a part once, and goes back to it', () async {
      MediaSkips.instance.loader = (media, length) async {
        expect((media.id, length), (_episode.id, const Duration(minutes: 1)));
        return [_skip(10, 20), _skip(40, 60, id: 'b')];
      };
      await play(_episode);
      reach(9);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(seeks(), isEmpty);
      reach(10.2);
      await waitUntil(() => skipped.isNotEmpty);
      expect(seeks(), [20000]);
      expect(skipped.single.mediaId, _episode.id);
      expect(skipped.single.from, const Duration(milliseconds: 10200));

      await handler.undoSkip(skipped.single);
      expect(seeks(), [20000, 10200]);
      reach(12);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(seeks(), hasLength(2), reason: 'it plays now');

      // The end of the episode ends it: the jump stops before.
      reach(41);
      await waitUntil(() => skipped.length > 1);
      expect(seeks().last, 59000);
    });

    test('hears songs and unmarked episodes whole', () async {
      var asked = 0;
      MediaSkips.instance.loader = (_, _) async {
        asked++;
        return null;
      };
      await play(testTracks.first);
      reach(5);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(asked, 0);
      await play(_episode);
      reach(5);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(asked, 1, reason: 'a failed lookup rests');
      expect(seeks(), isEmpty);
    });
  });

  testWidgets('a skip is told, with a way back', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final runtime = MusicPlayerRuntime();
    addTearDown(runtime.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          musicPlayerRuntimeProvider.overrideWithValue(runtime),
          playbackStateProvider.overrideWith(
            (_) => const Stream<PlaybackState>.empty(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) =>
              AppScaffoldMessenger(child: PlaybackFeedback(child: child!)),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    runtime.notifySkippedPart((
      mediaId: 'episode',
      part: EpisodePart.introOutro,
      from: Duration.zero,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Skipped an intro or ending'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Skipped an intro or ending'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
