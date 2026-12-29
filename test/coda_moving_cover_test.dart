import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/playlist_screen.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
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
        testWidgets('a $shape moving cover of $kind plays centered in the '
            'place of $still', (tester) async {
          final before = VideoPlayerPlatform.instance;
          VideoPlayerPlatform.instance = _Video(size);
          addTearDown(() => VideoPlayerPlatform.instance = before);
          await pumpCoda(
            tester,
            home: page(cover: 'https://example.com/a/$still', video: _motion),
          );
          await settleCoda(tester);

          final video = find.byType(VideoPlayer);
          expect(video, findsOneWidget);
          final frame = tester.getRect(
            find.ancestor(of: video, matching: find.byType(FittedBox)).first,
          );
          final picture = tester.getRect(video);
          final name = tester.getRect(find.text('Blue').last);
          expect(frame.width, closeTo(frame.height, 0.5));
          expect(frame.right, lessThan(name.left));
          expect(picture.width, closeTo(frame.width, 0.5));
          expect(picture.center.dx, closeTo(frame.center.dx, 0.5));
          expect(picture.center.dy, closeTo(frame.center.dy, 0.5));
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 6));
        });
      }
    }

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
