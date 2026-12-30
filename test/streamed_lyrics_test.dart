import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/services/streamed_lyrics.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/utils/stream_source.dart';

MediaItem _song(String id, {String? source, String artist = 'Artist'}) {
  final stream = streamSource(extensionId: 'example-a', trackId: id);
  return MediaItem(
    id: source ?? stream,
    title: 'Song $id',
    artist: artist,
    extras: {'source': source ?? stream},
  );
}

void main() {
  late List<String> searched;
  late Future<String> Function(MediaItem item) answer;

  PlayerMetadataController controller() {
    final made = PlayerMetadataController(
      readMetadata: (_) async => const {},
      parseLyrics: (raw) async => LyricsParser.parse(raw ?? ''),
      fetchOnlineLyrics: (item) {
        searched.add(item.title);
        return answer(item);
      },
    );
    addTearDown(made.dispose);
    return made;
  }

  setUp(() {
    searched = [];
    answer = (item) async => '[00:01.00]Words of ${item.title}';
  });

  test('a streamed song finds its lyrics by itself, once', () async {
    final player = controller();
    await player.load(_song('1'));
    await pumpEventQueue();
    expect(player.lyrics.lines.single.text, 'Words of Song 1');
    // Its item changes as it starts to play.
    await player.load(
      _song('1').copyWith(duration: const Duration(minutes: 3)),
    );
    await pumpEventQueue();
    expect(searched, ['Song 1']);
    expect(player.lyrics.lines.single.text, 'Words of Song 1');
  });

  test('a song without lyrics is not asked for again and again', () async {
    answer = (_) async => '';
    final player = controller();
    for (var i = 0; i < 3; i++) {
      await player.load(_song('1'));
      await pumpEventQueue();
    }
    expect(searched, ['Song 1']);
    expect(player.onlineSearchMissed, isTrue);
    // Asked for by hand it is.
    await player.searchOnline();
    expect(searched, hasLength(2));
  });

  test('lyrics of the song before never show on the next', () async {
    final first = Completer<String>();
    answer = (item) => item.title == 'Song 1'
        ? first.future
        : Future.value('[00:01.00]Words of ${item.title}');
    final player = controller();
    await player.load(_song('1'));
    await player.load(_song('2'));
    await pumpEventQueue();
    first.complete('[00:01.00]Late words');
    await pumpEventQueue();
    expect(searched, ['Song 1', 'Song 2']);
    expect(player.lyrics.lines.single.text, 'Words of Song 2');
  });

  test('files and plain addresses are left alone', () async {
    final player = controller();
    await player.load(_song('1', source: '/music/song.flac'));
    await player.load(_song('2', source: 'https://example.invalid/song.mp3'));
    await player.load(_song('3', artist: ''));
    await pumpEventQueue();
    expect(searched, isEmpty);
  });

  test('readers of one song share its search', () async {
    var searches = 0;
    var words = 'Words';
    final lyrics = StreamedLyrics((_) async {
      searches++;
      return words;
    }, size: 2);
    expect(await Future.wait([lyrics.of(_song('1')), lyrics.of(_song('1'))]), [
      'Words',
      'Words',
    ]);
    expect(searches, 1);
    // Only the last two are kept.
    await lyrics.of(_song('2'));
    await lyrics.of(_song('1'));
    await lyrics.of(_song('3'));
    expect(searches, 3);
    await lyrics.of(_song('1'));
    expect(searches, 3);
    await lyrics.of(_song('2'));
    expect(searches, 4);

    words = ' ';
    await lyrics.of(_song('4'));
    await lyrics.of(_song('4'));
    expect(searches, 6);
  });

  test('a failed search is made again', () async {
    var searches = 0;
    final lyrics = StreamedLyrics((_) async {
      searches++;
      if (searches == 1) throw StateError('offline');
      return 'Words';
    });
    await expectLater(lyrics.of(_song('1')), throwsStateError);
    expect(await lyrics.of(_song('1')), 'Words');
  });
}
