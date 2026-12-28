import 'package:audio_service/audio_service.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/radio_provider.dart';
import 'package:mornye/screens/radio/radio_saved_screen.dart';
import 'package:mornye/screens/radio_tab.dart';
import 'package:mornye/widgets/audio_output_button.dart';
import 'package:mornye/widgets/coda/coda_action_sheet.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/player_volume_control.dart';
import 'package:mornye/widgets/radio/radio_station_tile.dart';

import 'support/coda_app.dart';

RadioStation _station(String name) => RadioStation(
  id: RadioStation.directoryIdFor('uuid-$name'),
  directoryId: 'uuid-$name',
  name: name,
  streamUrl: 'https://radio.example.com/${name.hashCode}',
  country: 'Germany',
  countryCode: 'DE',
  tags: const ['jazz'],
);

final _kiss = _station('Kiss 98.8 FM');
final _jazz = _station('Jazz24');
final _talk = _station('Talk 660 AM');

class _Radio extends RadioNotifier {
  _Radio(this.favorites, this.recents);

  final List<RadioStation> favorites;
  final List<RadioStation> recents;
  final played = <String>[];

  @override
  RadioState build() =>
      RadioState(favorites: favorites, recents: recents, isLoaded: true);

  @override
  Future<bool> toggleFavorite(RadioStation station) async {
    final saved = state.isFavorite(station.id);
    state = state.copyWith(
      favorites: [
        for (final other in state.favorites)
          if (other.id != station.id) other,
        if (!saved) station,
      ],
    );
    return !saved;
  }

  @override
  Future<void> play(RadioStation station, {List<RadioStation>? among}) async =>
      played.add(station.name);
}

class _Directory extends RadioDirectory {
  _Directory(this.stations);

  final List<RadioStation> stations;

  @override
  Future<List<RadioStation>> search(RadioStationQuery query) async =>
      query.offset > 0 ? const [] : stations;

  @override
  Future<List<RadioStation>> topInCountry(
    String countryCode, {
    RadioStationOrder order = RadioStationOrder.clicks,
    int limit = 50,
    int offset = 0,
  }) async => stations;

  @override
  Future<List<RadioStation>> topByClicks({int limit = 50}) async => stations;

  @override
  Future<List<RadioCountry>> countries() async => const [
    RadioCountry(name: 'Germany', code: 'DE', stationCount: 3),
  ];

  @override
  Future<List<RadioTag>> tags({int limit = 100}) async => const [];
}

Future<_Radio> _open(
  WidgetTester tester, {
  RadioStation? playing,
  bool paper = false,
  Size size = codaPhone,
  double textScale = 1,
}) async {
  final radio = _Radio([_kiss, _jazz], [_talk]);
  addTearDown(() => radioTabPage.value = RadioTabPage.stations);
  await pumpCoda(
    tester,
    home: const RadioTab(),
    paper: paper,
    size: size,
    textScale: textScale,
    item: playing == null
        ? null
        : MediaItem(
            id: playing.id,
            title: playing.name,
            extras: {
              'kind': 'radio',
              'collectionId': playing.id,
              'liveTitle': 'Coldplay - The Scientist',
            },
          ),
    playing: playing != null,
    overrides: [
      radioProvider.overrideWith(() => radio),
      radioDirectoryProvider.overrideWithValue(_Directory([_talk])),
      radioListenerCountryProvider.overrideWithValue('DE'),
    ],
  );
  await tester.pumpAndSettle();
  return radio;
}

void main() {
  setUpCoda();

  testWidgets('the dial shows the frequency, the song and every control', (
    tester,
  ) async {
    await _open(tester, playing: _kiss);
    expect(find.text('98.8'), findsOneWidget);
    expect(find.text('FM'), findsOneWidget);
    expect(find.text('Kiss'), findsWidgets);
    expect(find.text('Coldplay - The Scientist'), findsOneWidget);
    for (final key in ['menu', 'saved', 'share', 'previous', 'play', 'next']) {
      expect(find.byKey(ValueKey('radio-tuner-$key')), findsOneWidget);
    }
    expect(find.byType(AudioOutputButton), findsOneWidget);
    expect(find.byType(PlayerVolumeControl), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.pause_fill), findsWidgets);
  });

  testWidgets('next turns the dial and radio that plays follows it', (
    tester,
  ) async {
    final radio = await _open(tester, playing: _kiss);
    await tester.tap(find.byKey(const ValueKey('radio-tuner-next')));
    await tester.pumpAndSettle();
    // A station without a frequency has its name in its place.
    expect(find.text('98.8'), findsNothing);
    expect(find.text('Jazz24'), findsWidgets);
    await tester.pump(const Duration(seconds: 1));
    expect(radio.played, ['Jazz24']);
  });

  testWidgets('silent radio only starts from play', (tester) async {
    final radio = await _open(tester);
    await tester.tap(find.byKey(const ValueKey('radio-tuner-next')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(radio.played, isEmpty);
    await tester.tap(find.byKey(const ValueKey('radio-tuner-play')));
    await tester.pump();
    expect(radio.played, hasLength(1));
  });

  testWidgets('the star saves and the menu opens as a sheet', (tester) async {
    final radio = await _open(tester, playing: _kiss);
    await tester.tap(find.byKey(ValueKey('radio-tuner-heart:${_kiss.id}')));
    await tester.pumpAndSettle();
    expect(radio.state.isFavorite(_kiss.id), isFalse);
    await tester.tap(find.byKey(const ValueKey('radio-tuner-menu')));
    await tester.pumpAndSettle();
    expect(find.byType(CodaActionSheet), findsOneWidget);
  });

  testWidgets('the starred list opens the saved stations', (tester) async {
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('radio-tuner-saved')));
    await tester.pumpAndSettle();
    final page = find.byType(RadioSavedScreen);
    expect(page, findsOneWidget);
    expect(
      find.descendant(of: page, matching: find.byType(RadioStationTile)),
      findsNWidgets(3),
    );
  });

  testWidgets('everything Mornye has on the page is still there', (
    tester,
  ) async {
    await _open(tester, playing: _kiss);
    final bands = <String>{};
    for (var step = 0; step < 12; step++) {
      for (final band in tester.widgetList<CodaSectionBand>(
        find.byType(CodaSectionBand),
      )) {
        bands.add(band.title);
      }
      await tester.drag(
        find.byType(CustomScrollView).last,
        const Offset(0, -300),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
    }
    expect(
      bands,
      containsAll([
        'Your stations',
        'Recently played',
        'Popular worldwide',
        'Browse',
      ]),
    );
    expect(bands.where((title) => title.startsWith('Popular')), hasLength(2));
  });

  for (final (size, scale) in [(codaKompakt, 1.0), (codaKompakt, 1.6)]) {
    testWidgets('fits the Mudita Kompakt on paper at text size $scale', (
      tester,
    ) async {
      await _open(
        tester,
        playing: _kiss,
        paper: true,
        size: size,
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('98.8'), findsOneWidget);
    });
  }
}
