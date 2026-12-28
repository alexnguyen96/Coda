import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/artist_concert.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/track_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/artist_screen.dart';
import 'package:mornye/widgets/album_detail_header.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

import 'support/coda_app.dart';

ArtistAlbum _album(String type, int index) => ArtistAlbum(
  id: '$type$index',
  name: '$type $index',
  releaseDate: '20${10 + index}-05-01',
  totalTracks: 9,
  albumType: type,
  artists: 'Ann',
);

Track _track(int index) => Track(
  id: 'song$index',
  name: 'Song $index',
  artistName: 'Ann',
  albumName: 'Blue',
  duration: 200,
  trackNumber: index + 1,
);

Widget _artist() => ArtistScreen(
  artistId: 'ann',
  artistName: 'Ann',
  extensionId: 'example',
  monthlyListeners: 1200,
  topTracks: [for (var i = 0; i < 7; i++) _track(i)],
  releases: [_album('album', 7)],
  concerts: [
    ArtistConcert(
      id: 'c',
      location: 'Berlin',
      venue: 'Arena',
      date: DateTime(2099, 5, 2),
      hasTime: false,
    ),
  ],
  albums: [
    for (final type in ['album', 'single', 'compilation'])
      for (var i = 0; i < 4; i++) _album(type, i),
  ],
);

Widget _albumPage({String? cover}) => AlbumScreen(
  albumId: 'blue',
  albumName: 'Blue',
  coverUrl: cover,
  extensionId: 'example',
  artistId: 'ann',
  artistName: 'Ann',
  tracks: [for (var i = 0; i < 3; i++) _track(i)],
);

void main() {
  setUpCoda();

  for (final paper in [false, true]) {
    testWidgets('an artist keeps every section, paper: $paper', (tester) async {
      await pumpCoda(
        tester,
        home: _artist(),
        paper: paper,
        size: paper ? codaKompakt : codaPhone,
      );
      await settleCoda(tester);
      expect(find.text('Upcoming Concerts'), findsOneWidget);
      for (final name in [
        'Shuffle',
        'Download Discography',
        'Add to Favorite Artists',
      ]) {
        expect(find.byTooltip(name), findsOneWidget, reason: name);
      }
      final bands = <String>{};
      for (var turn = 0; turn < 12; turn++) {
        for (final band in tester.widgetList<CodaSectionBand>(
          find.byType(CodaSectionBand, skipOffstage: false),
        )) {
          bands.add(band.title);
        }
        await tester.dragFrom(const Offset(160, 400), const Offset(0, -260));
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(bands, {
        'Latest Release',
        'Popular',
        'Releases',
        'Albums',
        'Singles & EPs',
        'Compilations',
      });
    });

    testWidgets('no button hides in its ground, paper: $paper', (tester) async {
      await pumpCoda(tester, home: _artist(), paper: paper);
      await settleCoda(tester);
      final page = tester.element(find.byType(CodaActionRow));
      for (final button
          in find
              .descendant(
                of: find.byType(CodaActionRow),
                matching: find.byType(RichText),
              )
              .evaluate()) {
        final color = (button.widget as RichText).text.style?.color;
        expect(color, isNotNull);
        expect(
          (color!.computeLuminance() -
                  Theme.of(page).colorScheme.surface.computeLuminance())
              .abs(),
          greaterThan(0.4),
        );
      }
    });
  }

  testWidgets('the page follows the app in the light and the dark', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await pumpCoda(tester, home: _albumPage(), brightness: brightness);
      await settleCoda(tester);
      final page = tester.element(find.byType(HeaderFilledButton));
      expect(Theme.of(page).brightness, brightness);
    }
  });

  testWidgets('an album has its cover before its name and its actions under '
      'both', (tester) async {
    await pumpCoda(tester, home: _albumPage());
    await settleCoda(tester);
    final cover = tester.getRect(find.byIcon(Icons.album).first);
    final name = tester.getRect(find.text('Blue').last);
    final artist = tester.getRect(find.text('Ann').first);
    final actions = tester.getRect(find.byType(CodaActionRow));
    expect(name.left, greaterThan(cover.right));
    expect(artist.left, closeTo(name.left, 1));
    expect(artist.top, greaterThanOrEqualTo(name.bottom));
    expect(actions.top, greaterThan(cover.bottom));
    for (final label in ['Love All', 'Add to Playlist']) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
    }
    expect(find.text('Download'), findsOneWidget);
  });

  testWidgets('a picture wider than tall takes the whole width', (
    tester,
  ) async {
    // The address names its size, as those of videos do.
    await pumpCoda(
      tester,
      home: _albumPage(cover: 'https://example.com/a/1280x720.jpg'),
    );
    await settleCoda(tester);
    final name = tester.getRect(find.text('Blue').last);
    expect(name.left, lessThan(30));
    expect(name.top, greaterThan(200));
  });
}
