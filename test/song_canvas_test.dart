import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/player_motion_artwork_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_canvas_provider.dart';
import 'package:mornye/services/motion_artwork_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/song_canvases.dart';
import 'package:shared_preferences/shared_preferences.dart';

WantedSong _wanted(String title) =>
    (title: title, artist: 'Ann', isrc: '', seconds: 200, source: title);

class _Account extends ServiceLibraryNotifier {
  _Account({this.linked = true}) : super(LibraryService.spotify);

  final bool linked;

  @override
  ServiceLibraryState build() => ServiceLibraryState(
    loaded: true,
    user: linked ? 'Ann' : null,
    playsSongs: linked,
  );
}

void main() {
  late Directory folder;
  late List<String> searched;
  late List<String> loaded;
  Object? problem;
  var mayLoad = true;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('canvas-');
    searched = [];
    loaded = [];
    problem = null;
    mayLoad = true;
  });
  tearDown(() => folder.deleteSync(recursive: true));

  SongCanvases canvases({int keptBytes = 1000}) => SongCanvases(
    keptBytes: keptBytes,
    directory: () async => folder,
    mayLoad: () async => mayLoad,
    search: (song) async {
      searched.add(song.title);
      if (problem case final Object problem?) throw problem;
      return song.title.startsWith('Still')
          ? null
          : Uri.https('canvas.example.invalid', '/${song.title}.mp4');
    },
    store: MotionArtworkStore(
      directory: () async => folder,
      validate: (_) async => true,
      download: (source, output) async {
        loaded.add(source);
        await File(output).writeAsBytes(List.filled(100, 1));
        return 9 / 16;
      },
    ),
  );

  test('a canvas is loaded once and stays on the device', () async {
    final first = canvases();
    final found = await first.find(_wanted('A'));
    expect(found!.source, startsWith('file:'));
    expect(found.aspectRatio, 9 / 16);
    expect(first.knows(_wanted('A')), isTrue);
    expect(first.known(_wanted('A')), found);
    expect(await first.find(_wanted('A')), found);
    // Another start finds the file.
    expect(await canvases().find(_wanted('A')), found);
    expect(searched, ['A']);
    expect(loaded, ['https://canvas.example.invalid/A.mp4']);
  });

  test('a song without one is asked about once, a failure again', () async {
    final songs = canvases();
    expect(await songs.find(_wanted('Still')), isNull);
    expect(await songs.find(_wanted('Still')), isNull);
    expect(searched, ['Still']);
    problem = const ServiceException(ServiceProblem.offline);
    expect(await songs.find(_wanted('B')), isNull);
    expect(songs.knows(_wanted('B')), isFalse);
    problem = StateError('broken');
    expect(await songs.find(_wanted('B')), isNull);
    problem = null;
    expect(await songs.find(_wanted('B')), isNotNull);
  });

  test('nothing is asked for where nothing may load', () async {
    final songs = canvases();
    mayLoad = false;
    expect(await songs.find(_wanted('A')), isNull);
    expect(searched, isEmpty);
    mayLoad = true;
    expect(await songs.find(_wanted('A')), isNotNull);
    mayLoad = false;
    expect(await canvases().find(_wanted('A')), isNotNull);
  });

  test('the oldest go when they take too much space', () async {
    final songs = canvases(keptBytes: 250);
    for (final (index, title) in ['A', 'B', 'C'].indexed) {
      final canvas = await songs.find(_wanted(title));
      await pumpEventQueue(times: 50);
      final file = File.fromUri(Uri.parse(canvas!.source));
      if (file.existsSync()) {
        file.setLastModifiedSync(DateTime(2100, 1, index + 1));
      }
    }
    final last = await songs.find(_wanted('D'));
    for (var i = 0; i < 100 && songs.knows(_wanted('B')); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final left = folder.listSync().where((f) => f.path.endsWith('.mp4'));
    expect(left, hasLength(lessThanOrEqualTo(3)));
    expect(File.fromUri(Uri.parse(last!.source)).existsSync(), isTrue);
    expect(songs.knows(_wanted('A')), isFalse);
  });

  group('the player', () {
    final song = playedSongOf(
      const MediaItem(
        id: 'a',
        title: 'A',
        artist: 'Ann',
        album: 'Blue',
        duration: Duration(seconds: 200),
        extras: {'source': 'here'},
      ),
    );

    ProviderContainer open({
      MotionArtwork? own,
      bool linked = true,
      Duration pause = Duration.zero,
    }) {
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          serviceLibraryProvider(
            LibraryService.spotify,
          ).overrideWith(() => _Account(linked: linked)),
          songMotionArtworkProvider.overrideWith((ref, song) async => own),
          songCanvasPauseProvider.overrideWithValue(pause),
          songCanvasesProvider.overrideWithValue(canvases()),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Future<List<String?>> watch(ProviderContainer container) async {
      final shown = <String?>[];
      container.listen(playedSongMotionProvider(song), (_, next) {
        if (next.hasValue) shown.add(next.value?.source);
      }, fireImmediately: true);
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return shown;
    }

    test('shows the still cover, then the canvas', () async {
      final shown = await watch(open());
      expect(shown, [null, startsWith('file:')]);
      expect(searched, ['A']);
    });

    test('keeps an animated cover the album has', () async {
      const own = MotionArtwork('file:///cover.mp4');
      expect(await watch(open(own: own)), [own.source]);
      expect(searched, isEmpty);
    });

    test('asks for none without an account or when turned off', () async {
      expect(await watch(open(linked: false)), [null]);
      final off = open();
      off.read(settingsProvider.notifier).setSongCanvas(false);
      expect(await watch(off), [null]);
      expect(searched, isEmpty);
    });

    test('a song skipped at once is not looked for', () async {
      final container = open(pause: const Duration(milliseconds: 50));
      final listening = container.listen(
        playedSongMotionProvider(song),
        (_, _) {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      listening.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(searched, isEmpty);
    });
  });
}
