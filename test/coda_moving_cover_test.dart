import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/playlist_screen.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/track_card.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/coda_app.dart';

/// Plays a picture of [size] that never ends.
class _Video extends VideoPlayerPlatform {
  _Video(this.size);

  final Size size;
  int _players = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async =>
      ++_players;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 30),
      size: size,
    ),
  );

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  @override
  Future<void> dispose(int playerId) async {}
}

const _motion = 'https://example.com/cover.mp4';

List<Track> _songs() => [
  for (var i = 0; i < 6; i++)
    Track(
      id: 'song$i',
      name: 'Song $i',
      artistName: 'Ann',
      albumName: 'Blue',
      duration: 200,
      trackNumber: i + 1,
    ),
];

Widget _album({String? cover, String? video}) => AlbumScreen(
  albumId: 'blue',
  albumName: 'Blue',
  coverUrl: cover,
  headerVideoUrl: video,
  extensionId: 'example',
  artistId: 'ann',
  artistName: 'Ann',
  tracks: _songs(),
);

Widget _playlist({String? cover, String? video}) => PlaylistScreen(
  playlistName: 'Blue',
  coverUrl: cover,
  headerVideoUrl: video,
  playlistId: 'example:blue',
  tracks: _songs(),
);

void main() {
  setUpCoda();

  for (final (kind, page) in [
    ('an album', _album),
    ('a playlist', _playlist),
  ]) {
    for (final (shape, size) in [
      ('square', const Size(1080, 1080)),
      ('tall', const Size(900, 1200)),
    ]) {
      // The size in its address makes the still one wider than tall.
      for (final still in ['cover.jpg', '1280x720.jpg']) {
        testWidgets('a $shape moving cover of $kind fills the top over '
            '$still', (tester) async {
          final before = VideoPlayerPlatform.instance;
          VideoPlayerPlatform.instance = _Video(size);
          addTearDown(() => VideoPlayerPlatform.instance = before);
          await pumpCoda(
            tester,
            home: page(
              cover: 'https://example.com/a/$still',
              video: 'https://example.com/$shape.mp4',
            ),
          );
          await settleCoda(tester, 60);

          final video = find.byType(VideoPlayer);
          expect(video, findsOneWidget);
          final frame = tester.getRect(
            find.ancestor(of: video, matching: find.byType(FittedBox)).first,
          );
          final picture = tester.getRect(video);
          // From the very top of the screen, all of it.
          expect(frame.topLeft, Offset.zero);
          expect(frame.width, codaPhone.width);
          expect(picture.width, closeTo(frame.width, 0.5));
          expect(picture.height, closeTo(frame.height, 0.5));
          expect(
            frame.height,
            closeTo(frame.width * size.height / size.width, 0.5),
          );
          final name = tester.getRect(find.text('Blue').last);
          expect(name.top, greaterThan(codaPhone.width * 0.9));
          expect(name.bottom, lessThan(frame.bottom));
          final row = tester.getRect(find.byType(TrackCard).first);
          expect(row.top, greaterThanOrEqualTo(frame.bottom));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 6));
        });
      }
    }

    testWidgets('a moving cover of $kind stays small and still on paper', (
      tester,
    ) async {
      final before = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = _Video(const Size(900, 1200));
      addTearDown(() => VideoPlayerPlatform.instance = before);
      await pumpCoda(
        tester,
        home: page(cover: 'https://example.com/a/cover.jpg', video: _motion),
        paper: true,
        size: codaKompakt,
      );
      await settleCoda(tester);
      expect(find.byType(VideoPlayer), findsNothing);
      expect(
        tester.getRect(find.text('Blue').last).top,
        lessThan(codaKompakt.width * 0.6),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the bar over a moving cover of $kind fills in as the name '
        'reaches it', (tester) async {
      final before = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = _Video(const Size(900, 1200));
      addTearDown(() => VideoPlayerPlatform.instance = before);
      await pumpCoda(
        tester,
        home: page(cover: 'https://example.com/a/cover.jpg', video: _motion),
        size: const Size(390, 500),
      );
      await settleCoda(tester);
      bool clear() =>
          tester.widget<CodaSliverNavBar>(find.byType(CodaSliverNavBar)).clear;
      final pages = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(clear(), isTrue);
      pages.position.jumpTo(200);
      await settleCoda(tester);
      expect(clear(), isTrue);
      pages.position.jumpTo(330);
      await settleCoda(tester);
      expect(clear(), isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('$kind without a cover has no accent color', (tester) async {
      await pumpCoda(tester, home: page());
      await settleCoda(tester);
      final actions = tester.element(find.byType(CodaActions).first);
      final scheme = Theme.of(actions).colorScheme;
      expect(scheme.primary, scheme.onSurface);
      final song = tester.element(find.text('Song 0'));
      expect(Theme.of(song).colorScheme.primary, scheme.onSurface);
    });

    testWidgets('the songs of $kind are close together', (tester) async {
      await pumpCoda(tester, home: page());
      await settleCoda(tester);
      final rows = find.byType(TrackCard);
      final step =
          tester.getTopLeft(rows.at(1)) - tester.getTopLeft(rows.at(0));
      expect(step.dy, inInclusiveRange(44, 58));
    });
  }
}
