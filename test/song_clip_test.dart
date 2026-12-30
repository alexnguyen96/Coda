import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/services/song_clip_match.dart';
import 'package:mornye/services/song_clip_memory.dart';
import 'package:mornye/services/song_clip_sync.dart';
import 'package:mornye/services/song_clips.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/stream_relay.dart';

import 'support/clip_fakes.dart';

Duration ms(int value) => Duration(milliseconds: value);

final map = SongClipMap([
  SongClipPart(song: ms(0), clip: ms(12000), length: ms(60000)),
  SongClipPart(song: ms(60000), clip: ms(80000), length: ms(30000)),
  SongClipPart(song: ms(110000), clip: ms(112000), length: ms(50000)),
]);

void main() {
  test('a clip is read with a picture and a sound of its own', () {
    final clip = SongClip.fromReply(
      'example-a',
      clipReply('v1'),
      now: DateTime(2026),
    );
    expect((clip.id, clip.title, clip.artist), ('v1', 'Clip v1', 'Band'));
    expect((clip.width, clip.height), (1280, 720));
    expect(clip.duration, ms(200000));
    expect(clip.picture.container, 'mp4');
    // What the host says is passed on: it is no kind of song.
    expect(clip.picture.contentType, isNull);
    expect(clip.picture.headers, {'User-Agent': 'Example'});
    expect(clip.picture.rangeBytes, 1048576);
    expect(clip.sound.contentType, 'audio/mp4');
    for (final reply in [
      clipReply('v1')..['url'] = 'file:///a',
      clipReply('v1')..remove('sound'),
    ]) {
      expect(
        () => SongClip.fromReply('example-a', reply, now: DateTime(2026)),
        throwsA(isA<SongStreamException>()),
      );
    }
  });

  test('the clip has its own moment for every moment of the song', () {
    expect(map.at(ms(0)), ms(12000));
    expect(map.at(ms(59999)), ms(71999));
    expect(map.at(ms(60000)), ms(80000));
    expect(map.at(ms(95000)), isNull, reason: 'the clip leaves it out');
    expect(map.at(ms(110500)), ms(112500));
    expect(map.at(ms(160000)), isNull);
    expect(const SongClipMap([]).at(Duration.zero), isNull);
    expect(SongClipMap.fromJson(jsonDecode(jsonEncode(map.toJson()))), map);
    for (final broken in [
      null,
      const <Object>[],
      [1],
      [
        [1, 2],
      ],
      [
        [1, 2, '3'],
      ],
      [
        [-1, 0, 5],
      ],
    ]) {
      expect(SongClipMap.fromJson(broken), isNull);
    }
  });

  group('what was found out', () {
    late Directory folder;
    var now = DateTime(2026, 12, 1);

    setUp(() async {
      now = DateTime(2026, 12, 1);
      folder = await Directory.systemTemp.createTemp('clip-memory-');
    });
    tearDown(() => folder.delete(recursive: true));

    SongClipMemory memory() =>
        SongClipMemory(directory: () async => folder, now: () => now);

    test('is there the next time the app runs', () async {
      await memory().keep('a', extensionId: 'example-a', id: 'v1', map: map);
      final found = (await memory().find('a'))!;
      expect(
        (found.extensionId, found.id, found.map),
        ('example-a', 'v1', map),
      );
      expect(await memory().find('b'), isNull);
    });

    test('that there is no clip is asked again after some days', () async {
      final kept = memory();
      await kept.keep('a');
      expect((await kept.find('a'))!.map, isNull);
      now = now.add(const Duration(days: 4));
      expect(await kept.find('a'), isNull);
    });

    test('a broken file is none', () async {
      await File('${folder.path}/song_clips.json').writeAsString('{"a": [');
      expect(await memory().find('a'), isNull);
    });
  });

  group('the clip of a song', () {
    late Directory folder;
    late StreamRelay relay;
    late FakeClipMatcher matcher;
    final asked = <(String, String?, String, bool)>[];
    var answers = <String, List<Map<String, dynamic>>>{};
    Object? fails;
    var clock = DateTime(2026, 12, 1);

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('clips-');
      relay = StreamRelay();
      asked.clear();
      fails = null;
      clock = DateTime(2026, 12, 1);
      answers = {
        'example-a': [clipReply('v1'), clipReply('v2')],
      };
    });
    tearDown(() async {
      await relay.dispose();
      await folder.delete(recursive: true);
    });

    SongClips clips(List<SongClipMatch?> matches) => SongClips(
      relay: relay,
      matcher: matcher = FakeClipMatcher(matches),
      memory: SongClipMemory(directory: () async => folder, now: () => clock),
      lookup:
          (
            extensionId,
            track, {
            required maxHeight,
            id,
            skip = const [],
            forceRefresh = false,
          }) async {
            asked.add((extensionId, id, skip.join(' '), forceRefresh));
            if (fails case final error?) throw error;
            final all = answers[extensionId] ?? const [];
            return all
                .where((clip) => id == null || clip['id'] == id)
                .where((clip) => !skip.contains(clip['id']))
                .firstOrNull;
          },
    );
    SongClipRequest song({String? sound = '/music/a.flac', int length = 180}) =>
        SongClipRequest(
          track: const {'name': 'Signal', 'artists': 'Band'},
          title: 'Signal',
          artist: 'Band',
          length: Duration(seconds: length),
          sound: sound,
        );
    Future<OpenSongClip?> open(
      SongClips clips, {
      SongClipRequest? request,
      List<String> extensions = const ['example-a'],
    }) => clips.open(request ?? song(), extensions: extensions, maxHeight: 720);

    test('is the first whose sound is the song, and is known then', () async {
      final finder = clips([SongClipMatch(map, .1), SongClipMatch(map, .9)]);
      final clip = (await open(finder))!;
      expect(clip.clip.id, 'v2');
      expect(clip.map, map);
      expect(clip.address.host, '127.0.0.1');
      expect(await finder.reaches(clip), isTrue);
      expect(asked, [
        ('example-a', null, '', false),
        ('example-a', null, 'v1', false),
      ]);
      expect(matcher.compared.map((pair) => pair.$1), [
        '/music/a.flac',
        '/music/a.flac',
      ]);
      expect(
        matcher.compared.every((pair) => StreamRelay.isRelayAddress(pair.$2)),
        isTrue,
      );
      await finder.close(clip);
      expect(await finder.reaches(clip), isFalse);

      asked.clear();
      // Another one reads it from the device.
      final saved = File('${folder.path}/song_clips.json');
      while (!saved.existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final again = clips(const []);
      expect((await open(again))!.clip.id, 'v2');
      expect(asked, [('example-a', 'v2', '', false)]);
      expect(matcher.compared, isEmpty);
    });

    test('is none when no sound fits, and is not looked for again', () async {
      final finder = clips([SongClipMatch(map, .2), SongClipMatch(map, .3)]);
      expect(await open(finder), isNull);
      asked.clear();
      expect(await open(finder), isNull);
      expect(asked, isEmpty);
      clock = clock.add(const Duration(days: 4));
      matcher.matches.addAll([null, null]);
      expect(await open(finder), isNull);
      expect(asked, isNotEmpty);
    });

    test(
      'runs beside a song of its length when no sound can be read',
      () async {
        final finder = clips([null]);
        final clip = await open(finder, request: song(length: 201));
        expect(clip!.map, SongClipMap.same(const Duration(seconds: 201)));
        expect(clip.clip.id, 'v1');
      },
    );

    test('that could not be compared may be found another time', () async {
      final finder = clips([null, null, SongClipMatch(map, .8)]);
      expect(await open(finder), isNull);
      expect((await open(finder))!.clip.id, 'v1');
      final without = await open(finder, request: song(sound: null, length: 9));
      expect(without, isNull);
    });

    test('comes from the next extension when one fails', () async {
      answers = {
        'example-b': [clipReply('b1')],
      };
      final finder = clips([SongClipMatch(map, .8)]);
      final clip = await open(finder, extensions: ['example-a', 'example-b']);
      expect(clip!.clip.extensionId, 'example-b');
      fails = StateError('busy');
      await expectLater(
        open(finder, request: song(length: 99)),
        throwsA(isA<StateError>()),
      );
    });

    test('is not given to someone who left', () async {
      final finder = clips([SongClipMatch(map, .9)]);
      final first = open(finder);
      final second = open(finder, request: song(length: 99));
      expect(await first, isNull);
      expect(await second, isNotNull);
      final third = open(finder, request: song(length: 98));
      finder.cancel();
      expect(await third, isNull);
    });
  });

  group('the picture', () {
    var clock = 0;
    var song = 0;
    var playing = true;
    var speed = 1.0;
    late FakeClipPicture picture;
    late SongClipSync sync;

    setUp(() {
      clock = 0;
      song = 0;
      playing = true;
      speed = 1;
      picture = FakeClipPicture(() => clock);
      sync = SongClipSync(map: map, picture: picture);
    });

    SongMoment now() => (position: ms(song), playing: playing, speed: speed);

    Future<void> run(int milliseconds) async {
      for (var left = milliseconds; left > 0; left -= 500) {
        await sync.follow(now);
        clock += 500;
        if (playing) song += (500 * speed).round();
      }
      await sync.follow(now);
    }

    int off() => map.at(ms(song))!.inMilliseconds - picture.at;

    test('starts where the song is and stays with it', () async {
      song = 5000;
      picture.seekTakes = 380;
      await run(6000);
      expect(sync.shown.value, isTrue);
      expect(picture.playing, isTrue);
      expect(off().abs(), lessThan(45));
      expect(picture.seeks, hasLength(1));
      // A jump later allows for the time the first one took.
      song = 40000;
      await run(500);
      expect(picture.seeks, hasLength(2));
      expect(off().abs(), lessThan(45));
    });

    test('jumps over a scene of its own and hides where it has none', () async {
      song = 58000;
      await run(4000);
      expect(off().abs(), lessThan(45));
      expect(picture.at, greaterThan(81000));
      song = 95000;
      await sync.follow(now);
      expect(sync.shown.value, isFalse);
      expect(picture.playing, isFalse);
      song = 111000;
      await run(1000);
      expect(sync.shown.value, isTrue);
      expect(off().abs(), lessThan(45));
    });

    test('a small distance is made up by its speed', () async {
      song = 5000;
      await run(2000);
      final jumps = picture.seeks.length;
      song += 200;
      await run(4000);
      expect(picture.seeks, hasLength(jumps));
      expect(picture.speeds.any((value) => value > 1.02), isTrue);
      expect(picture.speeds.every((value) => value <= 1.12), isTrue);
      expect(off().abs(), lessThan(45));
      expect(picture.speeds.last, 1);
    });

    test('pauses, seeks and runs at the speed of the song', () async {
      song = 5000;
      await run(1000);
      playing = false;
      await run(500);
      expect(picture.playing, isFalse);
      expect(off().abs(), lessThan(121));
      song = 30000;
      await run(500);
      expect(picture.at, 42000);
      playing = true;
      speed = 1.5;
      await run(3000);
      expect(picture.playing, isTrue);
      expect(picture.speeds.last, closeTo(1.5, .1));
      expect(off().abs(), lessThan(60));
    });

    test(
      'is left alone while it waits for its host, and after its end',
      () async {
        song = 5000;
        await run(1000);
        final jumps = picture.seeks.length;
        picture.waiting = true;
        song += 3000;
        await sync.follow(now);
        expect(picture.seeks, hasLength(jumps));
        picture.waiting = false;
        await sync.follow(now);
        expect(picture.seeks, hasLength(jumps + 1));
        sync.end();
        expect(sync.shown.value, isFalse);
        song = 20000;
        await sync.follow(now);
        expect(picture.seeks, hasLength(jumps + 1));
      },
    );
  });
}
