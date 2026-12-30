import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/artist_concert.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/providers/track_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/artist_screen.dart';
import 'package:mornye/theme/coda_tint.dart';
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

Widget _artist({int? listeners = 1200}) => ArtistScreen(
  artistId: 'ann',
  artistName: 'Ann',
  extensionId: 'example',
  monthlyListeners: listeners,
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

/// The status strip and the bar under it.
const _barEnd = 88.0;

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
      for (final name in ['Shuffle', 'Download Discography']) {
        expect(find.byTooltip(name), findsOneWidget, reason: name);
      }
      expect(find.byTooltip('Add to Favorite Artists'), findsNothing);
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
  }

  testWidgets('an artist has the buttons on the picture', (tester) async {
    await pumpCoda(tester, home: _artist(listeners: null));
    await settleCoda(tester);
    final name = find
        .text('Ann')
        .evaluate()
        .map((name) => tester.getRect(find.byWidget(name.widget)))
        .reduce((a, b) => a.height > b.height ? a : b);
    final band = tester.getRect(find.byType(CodaSectionBand).first);
    for (final label in ['Shuffle', 'Download Discography']) {
      final button = tester.getRect(find.byTooltip(label));
      expect(button.left, greaterThan(name.right), reason: label);
      expect(button.bottom, lessThanOrEqualTo(band.top), reason: label);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('an artist has the dark tone of the photo, in the '
        '${brightness.name}', (tester) async {
      await pumpCoda(
        tester,
        home: const ArtistScreen(
          artistId: 'ann',
          artistName: 'Ann',
          extensionId: 'example',
          headerImageUrl: 'https://example.com/ann.jpg',
          topTracks: [],
          albums: [],
        ),
        brightness: brightness,
      );
      await settleCoda(tester);
      final page = tester.element(find.byType(CodaActions).first);
      final scheme = Theme.of(page).colorScheme;
      expect(CodaTint.of(page), scheme.surface);
      expect(scheme.surface.computeLuminance(), lessThan(0.05));
      expect((scheme.onSurface, scheme.primary), (Colors.white, Colors.white));
      // Reading a photo that never arrives is given up.
      await tester.pump(const Duration(seconds: 6));
    });
  }

  testWidgets('the listeners stand under the name, level with the buttons', (
    tester,
  ) async {
    await pumpCoda(tester, home: _artist());
    await settleCoda(tester);
    final note = tester.getRect(find.textContaining('1.2K'));
    final shuffle = tester.getRect(find.byTooltip('Shuffle'));
    expect(note.center.dy, closeTo(shuffle.center.dy, 1));
    expect(note.right, lessThanOrEqualTo(shuffle.left));
    final name = tester.getRect(find.text('Ann').first);
    expect(name.bottom, lessThanOrEqualTo(note.top));
    expect(name.left, note.left);
  });

  testWidgets('an explicit album is told from the clean one of its name', (
    tester,
  ) async {
    const long = 'A Very Long Name That No Cover Is Wide Enough For';
    final albums = [
      for (final (index, explicit) in [true, false].indexed)
        ArtistAlbum(
          id: 'long$index',
          name: long,
          releaseDate: '2020-01-01',
          totalTracks: 9,
          albumType: 'album',
          artists: 'Ann',
          explicit: explicit,
        ),
    ];
    await pumpCoda(
      tester,
      home: ArtistScreen(
        artistId: 'ann',
        artistName: 'Ann',
        extensionId: 'example',
        topTracks: [_track(0)],
        albums: albums,
      ),
    );
    await settleCoda(tester);
    await tester.dragFrom(const Offset(200, 500), const Offset(0, -300));
    await settleCoda(tester);
    final captions = find.byType(CodaCoverCaption);
    expect(captions, findsNWidgets(2));
    final marks = find.descendant(
      of: captions,
      matching: find.byIcon(Icons.explicit),
    );
    // The mark stays inside the cover's width, after the cut name.
    expect(marks, findsOneWidget);
    final caption = tester.getRect(captions.first);
    final mark = tester.getRect(marks);
    expect(mark.right, lessThanOrEqualTo(caption.right));
    expect(caption.contains(mark.center), isTrue);
  });

  test('white can be read on the page of any cover', () {
    double contrast(Color page) => 1.05 / (page.computeLuminance() + 0.05);
    for (final brightness in Brightness.values) {
      for (var hue = 0; hue < 360; hue += 15) {
        for (final saturation in [0.0, 0.5, 1.0]) {
          for (final lightness in [0.0, 0.25, 0.5, 0.75, 1.0]) {
            final cover = HSLColor.fromAHSL(
              1,
              hue.toDouble(),
              saturation,
              lightness,
            ).toColor();
            expect(
              contrast(CodaTint.page(cover, brightness)),
              greaterThan(5.4),
              reason: '$cover $brightness',
            );
            expect(
              contrast(CodaTint.photoPage(cover)),
              greaterThan(9),
              reason: 'photo $cover',
            );
          }
        }
      }
    }
  });

  testWidgets('a page without a cover follows the app in the light and the '
      'dark', (tester) async {
    for (final brightness in Brightness.values) {
      await pumpCoda(tester, home: _albumPage(), brightness: brightness);
      await settleCoda(tester);
      final page = tester.element(find.byType(CodaActions).first);
      expect(Theme.of(page).brightness, brightness);
      expect(CodaTint.of(page), isNull);
    }
  });

  for (final paper in [false, true]) {
    testWidgets('a page takes the color of its cover, paper: $paper', (
      tester,
    ) async {
      await pumpCoda(
        tester,
        home: _albumPage(cover: 'https://example.com/blue.jpg'),
        paper: paper,
      );
      await settleCoda(tester);
      final page = tester.element(find.byType(CodaActions).first);
      final scheme = Theme.of(page).colorScheme;
      expect(CodaTint.of(page), paper ? isNull : scheme.surface);
      expect(scheme.onSurface, paper ? Colors.black : Colors.white);
      // Reading a cover that never arrives is given up.
      await tester.pump(const Duration(seconds: 6));
    });
  }

  testWidgets('an album has its buttons beside the cover, at its foot', (
    tester,
  ) async {
    await pumpCoda(tester, home: _albumPage());
    await settleCoda(tester);
    final cover = tester.getRect(find.byIcon(Icons.album).first);
    final name = tester.getRect(find.text('Blue').last);
    final artist = tester.getRect(find.text('Ann').first);
    expect(name.left, greaterThan(cover.right));
    expect(artist.left, closeTo(name.left, 1));
    expect(artist.top, greaterThanOrEqualTo(name.bottom));
    final song = tester.getRect(find.text('Song 0'));
    for (final label in [
      'Add to Playlist',
      'Add to Library',
      'Share',
      'Show menu',
    ]) {
      // Every song has a menu too.
      final button = tester.getRect(find.byTooltip(label).first);
      expect(button.left, greaterThanOrEqualTo(name.left - 1), reason: label);
      expect(button.top, greaterThanOrEqualTo(artist.bottom), reason: label);
      expect(button.bottom, lessThan(song.top), reason: label);
    }
    expect(find.byTooltip('Love All'), findsNothing);
    // Its songs are not here, so they stream, and it downloads once it is in
    // the Library.
    final play = tester.getRect(find.byTooltip('Play'));
    expect(cover.contains(play.center), isTrue);
    expect(find.text('Shuffle'), findsOneWidget);
    expect(find.byTooltip('Download'), findsNothing);
  });

  testWidgets('an album that cannot stream only downloads', (tester) async {
    await pumpCoda(
      tester,
      home: _albumPage(),
      overrides: [songsStreamProvider.overrideWithValue(false)],
    );
    await settleCoda(tester);
    expect(find.byTooltip('Download'), findsOneWidget);
    for (final label in ['Play', 'Shuffle', 'Add to Library']) {
      expect(find.byTooltip(label), findsNothing, reason: label);
    }
    expect(find.text('Shuffle'), findsNothing);
  });

  testWidgets('the bar takes the buttons over once the page has scrolled', (
    tester,
  ) async {
    await pumpCoda(tester, home: _albumPage(), size: const Size(390, 360));
    await settleCoda(tester);
    final share = tester.getTopLeft(find.byTooltip('Share'));
    expect(share.dy, greaterThan(_barEnd));
    await tester.dragFrom(const Offset(200, 300), const Offset(0, -240));
    await settleCoda(tester);
    expect(
      tester.getTopLeft(find.byTooltip('Share').last).dy,
      lessThan(_barEnd),
    );
  });

  testWidgets('a small screen keeps the bar its own buttons', (tester) async {
    await pumpCoda(tester, home: _albumPage(), size: codaKompakt, paper: true);
    await settleCoda(tester);
    expect(tester.getTopLeft(find.byTooltip('Share')).dy, lessThan(_barEnd));
    for (final label in ['Add to Playlist', 'Add to Library']) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
    }
    expect(find.byTooltip('Love All'), findsNothing);
  });

  testWidgets('Play is on the cover and Shuffle over the songs', (
    tester,
  ) async {
    var played = 0, shuffled = 0;
    await pumpCoda(
      tester,
      home: Scaffold(
        body: Builder(
          builder: (context) => CustomScrollView(
            slivers: AlbumDetailHeader(
              title: 'Road',
              expandedHeight: 300,
              showTitleInAppBar: false,
              background: const SizedBox(),
              coverBuilder: (_, side) => SizedBox.square(
                key: const ValueKey('cover'),
                dimension: side,
              ),
              actions: AlbumPlayActions(
                playLabel: 'Play',
                shuffleTooltip: 'Shuffle',
                onPlay: () => played++,
                onShuffle: () => shuffled++,
                onDownload: () {},
                onAddToPlaylist: () {},
              ),
            ).buildSlivers(context),
          ),
        ),
      ),
    );
    await settleCoda(tester);
    final cover = tester.getRect(find.byKey(const ValueKey('cover')));
    final play = tester.getRect(find.byTooltip('Play'));
    expect(cover.contains(play.center), isTrue);
    final shuffle = tester.getRect(find.text('Shuffle'));
    expect(shuffle.top, greaterThan(cover.bottom));
    for (final label in ['Save offline', 'Add to Playlist']) {
      final button = tester.getRect(find.byTooltip(label));
      expect(button.left, greaterThan(cover.right), reason: label);
    }
    await tester.tap(find.byTooltip('Play'));
    await tester.tap(find.text('Shuffle'));
    expect((played, shuffled), (1, 1));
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
    await tester.pump(const Duration(seconds: 6));
  });
}
