import 'package:audio_service/audio_service.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/app_localizations_en.dart';
import 'package:mornye/models/home_shortcut.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/track_provider.dart';
import 'package:mornye/providers/weekly_releases_provider.dart';
import 'package:mornye/screens/album_screen.dart';
import 'package:mornye/screens/artist_screen.dart';
import 'package:mornye/screens/now_playing_screen.dart';
import 'package:mornye/screens/weekly_releases_screen.dart';
import 'package:mornye/services/app_actions.dart';
import 'package:mornye/services/playback_notification.dart';
import 'package:mornye/utils/love_controls.dart';
import 'support/coda_app.dart';

final _loveWords = RegExp(r'\b(love|loved|favorites?)\b', caseSensitive: false);

final _loveIcons = {
  Icons.favorite,
  Icons.favorite_border,
  Icons.star,
  Icons.star_border,
  CupertinoIcons.heart,
  CupertinoIcons.heart_fill,
};

/// Neither a word nor a drawing on the page offers to love anything.
void _expectNoLove() {
  expect(find.textContaining(_loveWords), findsNothing);
  expect(
    find.byWidgetPredicate(
      (widget) =>
          widget is Tooltip && (widget.message ?? '').contains(_loveWords) ||
          widget is Icon && _loveIcons.contains(widget.icon),
    ),
    findsNothing,
  );
}

Track _song(int index) => Track(
  id: 'song$index',
  name: 'Song $index',
  artistName: 'Ann',
  albumName: 'Blue',
  duration: 200,
  trackNumber: index + 1,
);

void main() {
  setUpCoda();

  test('Coda has none, nor has Mornye on paper', () {
    for (final style in AppThemeStyle.values) {
      expect(
        LoveControls.inLook(style, paper: false),
        style != AppThemeStyle.coda,
        reason: style.name,
      );
    }
    expect(LoveControls.inLook(AppThemeStyle.mornye, paper: true), isFalse);
    expect(LoveControls.inLook(AppThemeStyle.material, paper: true), isTrue);
  });

  for (final paper in [false, true]) {
    final size = paper ? codaKompakt : codaPhone;

    testWidgets('the player and its menu, paper: $paper', (tester) async {
      await pumpCoda(
        tester,
        home: const NowPlayingScreen(),
        playerOpen: true,
        paper: paper,
        size: size,
        item: codaSong(),
      );
      await settleCoda(tester);
      _expectNoLove();
      await tester.tap(find.byKey(const ValueKey('coda-player-menu')));
      await settleCoda(tester);
      expect(find.text('Cancel'), findsOneWidget);
      _expectNoLove();
    });

    testWidgets('an album and the menu of a song, paper: $paper', (
      tester,
    ) async {
      await pumpCoda(
        tester,
        home: AlbumScreen(
          albumId: 'blue',
          albumName: 'Blue',
          extensionId: 'example',
          artistId: 'ann',
          artistName: 'Ann',
          tracks: [for (var i = 0; i < 3; i++) _song(i)],
        ),
        paper: paper,
        size: size,
      );
      await settleCoda(tester);
      _expectNoLove();
      await tester.tap(find.byTooltip('Show menu').last);
      await settleCoda(tester);
      expect(find.text('Cancel'), findsOneWidget);
      _expectNoLove();
    });

    testWidgets('the Library, with loved songs from before, paper: $paper', (
      tester,
    ) async {
      await pumpCoda(
        tester,
        paper: paper,
        size: size,
        collections: LibraryCollectionsState(
          isLoaded: true,
          loved: [
            CollectionTrackEntry(
              key: 'song0',
              track: _song(0),
              addedAt: DateTime(2026),
            ),
          ],
          favoriteArtists: [
            CollectionArtistEntry(
              key: 'example:ann',
              artistId: 'ann',
              providerId: 'example',
              name: 'Ann',
              addedAt: DateTime(2026),
            ),
          ],
        ),
      );
      for (final tab in ['Library', 'Home']) {
        await tester.tap(find.bySemanticsLabel(tab).last, warnIfMissed: false);
        await settleCoda(tester);
        _expectNoLove();
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('the menu of the mini player, paper: $paper', (tester) async {
      await pumpCoda(tester, paper: paper, size: size, item: codaSong());
      await tester.longPress(find.text('Style'));
      await settleCoda(tester);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Add to playlist'), findsOneWidget);
      expect(find.text('Go to Album'), findsOneWidget);
      expect(find.text('Go to Artist'), findsOneWidget);
      _expectNoLove();
      // A swipe over the bar changes songs.
      expect(find.text('Next track'), findsNothing);
      expect(find.text('Previous track'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('the queue, paper: $paper', (tester) async {
      final item = codaSong();
      await pumpCoda(
        tester,
        home: const NowPlayingScreen(),
        playerOpen: true,
        paper: paper,
        size: size,
        item: item,
        queue: [
          item,
          codaSong(id: 'after', title: 'After it'),
        ],
      );
      await tester.tap(find.byKey(const ValueKey('coda-player-queue')));
      await settleCoda(tester);
      expect(find.text('After it'), findsOneWidget);
      _expectNoLove();
    });

    testWidgets('an artist and what its page offers, paper: $paper', (
      tester,
    ) async {
      await pumpCoda(
        tester,
        home: ArtistScreen(
          artistId: 'ann',
          artistName: 'Ann',
          extensionId: 'example',
          monthlyListeners: 1200,
          albums: const [
            ArtistAlbum(
              id: 'blue',
              name: 'Blue',
              releaseDate: '2020-01-01',
              totalTracks: 10,
              albumType: 'album',
              artists: 'Ann',
            ),
          ],
          topTracks: [for (var i = 0; i < 3; i++) _song(i)],
        ),
        paper: paper,
        size: size,
      );
      await settleCoda(tester);
      expect(find.text('Ann'), findsWidgets);
      _expectNoLove();
      await tester.longPress(find.text('Song 0'));
      await settleCoda(tester);
      expect(find.text('Cancel'), findsOneWidget);
      _expectNoLove();
    });

    testWidgets('New Releases tells whom it follows, paper: $paper', (
      tester,
    ) async {
      await pumpCoda(
        tester,
        home: const WeeklyReleasesScreen(),
        paper: paper,
        size: size,
        overrides: [
          libraryArtistRowsProvider.overrideWith((ref) async => const []),
        ],
      );
      await settleCoda(tester);
      expect(find.text('No artists in your Library yet'), findsOneWidget);
      _expectNoLove();
    });
  }

  test('no shortcut leads to what is not there', () {
    bool offered(HomeShortcut shortcut) =>
        HomeShortcut.available(player: true).contains(shortcut);
    expect(HomeShortcut.loveOnly.any(offered), isFalse);
    // One chosen in another look gives its place to the next default.
    expect(
      HomeShortcut.resolve(['loved', 'shuffle']),
      isNot(contains(HomeShortcut.loved)),
    );
    LoveControls.shown = true;
    expect(HomeShortcut.loveOnly.every(offered), isTrue);
  });

  test('the notification has no star and keeps the controls in order', () {
    const item = MediaItem(id: 'song', title: 'Song');
    List<String?> names({required bool love}) => [
      for (final control in PlaybackNotification(
        love: love,
      ).controls(playing: true, item: item))
        control.customAction?.name ?? control.action.name,
    ];
    expect(names(love: true).first, PlaybackNotification.favoriteAction);
    expect(names(love: false), names(love: true).skip(1));
    // Previous, pause and next stay when it is folded.
    for (final love in [true, false]) {
      final notification = PlaybackNotification(love: love);
      expect(
        [
          for (final index in notification.compactIndices(item))
            names(love: love)[index],
        ],
        ['skipToPrevious', 'pause', 'skipToNext'],
        reason: 'love: $love',
      );
    }
  });

  test("the app icon's menu leaves Loved out and takes it back", () async {
    const channel = MethodChannel('com.zarz.mornye/app_actions');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final sent = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = AppActionService();
    await service.setTitles(AppLocalizationsEn(), love: false);
    await service.setTitles(AppLocalizationsEn());
    expect(
      [for (final call in sent) (call.arguments as Map).containsKey('loved')],
      [false, true],
    );
  });
}
