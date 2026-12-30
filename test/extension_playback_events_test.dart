import 'package:audio_service/audio_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/extension_playback_events.dart';
import 'package:mornye/utils/stream_source.dart';

MediaItem _song(String name, {String? source, int seconds = 200}) => MediaItem(
  id: source ?? 'file:///music/$name.flac',
  title: name,
  artist: 'Ann',
  duration: Duration(seconds: seconds),
  extras: {
    'source': source ?? 'file:///music/$name.flac',
    'playbackInstance': name,
    'displayMetadata': {'isrc': 'ISRC-$name'},
  },
);

/// Runs [body] with the events and what they said, as short words.
void _run(
  void Function(FakeAsync time, _Player player, List<Map<String, Object?>> said)
  body,
) => fakeAsync((time) {
  final start = DateTime(2026);
  DateTime now() => start.add(time.elapsed);
  final said = <Map<String, Object?>>[];
  final events = ExtensionPlaybackEvents(send: said.add, now: now);
  body(time, _Player(events, now), said);
  events.dispose();
  expect(time.pendingTimers, isEmpty);
});

class _Player {
  _Player(this.events, this._now);

  final ExtensionPlaybackEvents events;
  final DateTime Function() _now;

  void at(
    MediaItem? item, {
    int seconds = 0,
    bool playing = true,
    int index = 0,
    AudioProcessingState state = AudioProcessingState.ready,
  }) => events.update(
    item,
    PlaybackState(
      playing: playing,
      processingState: state,
      updatePosition: Duration(seconds: seconds),
      updateTime: _now(),
      queueIndex: index,
    ),
  );
}

List<String> _words(List<Map<String, Object?>> said) => [
  for (final event in said)
    [
      event['type'],
      ?event['reason'],
      if (event['track'] case final Map<String, Object?> track) track['name'],
    ].join(' '),
];

const _settle = Duration(milliseconds: 400);

void main() {
  test('a song starts once it sounds, and tells of every ten seconds', () {
    _run((time, player, said) {
      final song = _song('One');
      player.at(song, state: AudioProcessingState.loading);
      time.elapse(const Duration(seconds: 2));
      expect(said, isEmpty);
      player.at(song);
      time.elapse(_settle);
      expect(_words(said), ['start play One']);
      time.elapse(const Duration(seconds: 25));
      expect(_words(said).skip(1), ['progress One', 'progress One']);
      expect(said.last['position_ms'], closeTo(20000, 400));
      expect(said.last['played_ms'], 20000);
    });
  });

  test('a pause does not count as heard', () {
    _run((time, player, said) {
      final song = _song('One');
      player.at(song);
      time.elapse(const Duration(seconds: 5));
      player.at(song, seconds: 5, playing: false);
      time.elapse(const Duration(minutes: 5));
      player.at(song, seconds: 5);
      time.elapse(const Duration(seconds: 6));
      expect(_words(said), [
        'start play One',
        'pause One',
        'resume One',
        'progress One',
      ]);
      expect(said.last['played_ms'], 10000);
    });
  });

  test('leaving a song says whether it was skipped or heard to the end', () {
    _run((time, player, said) {
      final [one, two, three] = [_song('One'), _song('Two'), _song('Three')];
      player.at(one);
      time.elapse(const Duration(seconds: 3));
      player.at(two, index: 1);
      time.elapse(_settle);
      player.at(two, index: 1, seconds: 198);
      time.elapse(const Duration(seconds: 2));
      player.at(three, index: 2);
      time.elapse(_settle);
      player.at(one, index: 0);
      time.elapse(_settle);
      player.at(null, playing: false, state: AudioProcessingState.idle);
      time.elapse(_settle);
      expect(_words(said), [
        'start play One',
        'skip forward One',
        'start skip Two',
        'seek forward Two',
        'end finished Two',
        'start next Three',
        'skip other Three',
        'start skip One',
        'end stop One',
      ]);
    });
  });

  test('a seek is no drift of the clock', () {
    _run((time, player, said) {
      final song = _song('One');
      player.at(song);
      time.elapse(const Duration(seconds: 4));
      player.at(song, seconds: 5);
      time.elapse(_settle);
      player.at(song, seconds: 90);
      time.elapse(_settle);
      player.at(song, seconds: 30);
      time.elapse(_settle);
      expect(_words(said), [
        'start play One',
        'seek forward One',
        'seek backward One',
      ]);
    });
  });

  test('extensions hear of songs, not of files', () {
    _run((time, player, said) {
      final stream = streamSource(extensionId: 'example-a', trackId: 's/1');
      player.at(_song('One'));
      time.elapse(_settle);
      player.at(_song('Two', source: stream));
      time.elapse(_settle);
      expect('$said', isNot(contains('/music/')));
      expect(said.first['origin'], 'library');
      expect(said.last['origin'], 'stream');
      expect(said.last['provider'], 'example-a');
      expect(
        said.last['track'],
        allOf(
          containsPair('id', 's/1'),
          containsPair('kind', 'track'),
          containsPair('isrc', 'ISRC-Two'),
        ),
      );
    });
  });

  test('the next songs are told once', () {
    _run((time, player, said) {
      final next = [for (var i = 0; i < 9; i++) _song('$i')];
      player.events
        ..queue(next)
        ..queue(next.take(6))
        ..queue(next.skip(1));
      expect(said, hasLength(2));
      expect(said.first['next'], hasLength(5));
      player.events.online();
      expect(said.last['type'], 'online');
    });
  });
}
