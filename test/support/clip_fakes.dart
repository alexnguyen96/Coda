import 'package:flutter/widgets.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/services/song_clip_match.dart';
import 'package:mornye/services/song_clip_picture.dart';
import 'package:mornye/services/song_clips.dart';

/// What an extension answers for the clip [id].
Map<String, dynamic> clipReply(String id, {int durationMs = 200000}) => {
  'id': id,
  'title': 'Clip $id',
  'artist': 'Band',
  'url': 'https://media.example.invalid/$id.mp4',
  'protocol': 'progressive',
  'mime_type': 'video/mp4',
  'headers': {'User-Agent': 'Example'},
  'width': 1280,
  'height': 720,
  'duration_ms': durationMs,
  'range_bytes': 1048576,
  'sound': {
    'url': 'https://media.example.invalid/$id.m4a',
    'protocol': 'progressive',
    'mime_type': 'audio/mp4',
  },
};

OpenSongClip openClip(String id, SongClipMap map) => OpenSongClip(
  clip: SongClip.fromReply('example-a', clipReply(id), now: DateTime.now()),
  map: map,
  address: Uri.parse('http://127.0.0.1:1/$id/file.mp4'),
);

/// A picture that runs on [clock], in milliseconds, and takes [seekTakes]
/// until it moves again after a jump.
class FakeClipPicture implements ClipPicture {
  FakeClipPicture([this.clock = _still]);

  static int _still() => 0;

  final int Function() clock;
  int seekTakes = 0;
  Object? openFails;
  bool opened = false;
  bool disposed = false;
  final seeks = <Duration>[];
  final speeds = <double>[];

  int _at = 0;
  int _since = 0;
  double _speed = 1;

  @override
  bool playing = false;

  @override
  bool waiting = false;

  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);

  int get at => playing && clock() > _since
      ? _at + ((clock() - _since) * _speed).round()
      : _at;

  void _settle() {
    final now = at;
    _at = now;
    if (clock() > _since) _since = clock();
  }

  @override
  Future<void> open() async {
    if (openFails case final error?) throw error;
    opened = true;
  }

  @override
  Future<Duration?> position() async => Duration(milliseconds: at);

  @override
  Future<void> play() async {
    _settle();
    playing = true;
  }

  @override
  Future<void> pause() async {
    _settle();
    playing = false;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _at = position.inMilliseconds;
    _since = clock() + seekTakes;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _settle();
    speeds.add(speed);
    _speed = speed;
  }

  @override
  Future<void> dispose() async => disposed = true;

  @override
  double get aspectRatio => 16 / 9;

  @override
  Widget get view => const ColoredBox(
    key: ValueKey('fake-clip-picture'),
    color: Color(0xFF203040),
  );
}

/// Answers from [matches] by the clip's place in line; null is a sound that
/// cannot be read.
class FakeClipMatcher extends SongClipMatcher {
  FakeClipMatcher(this.matches);

  final List<SongClipMatch?> matches;
  final compared = <(String, String)>[];
  int cancels = 0;

  @override
  void cancel() => cancels++;

  @override
  Future<SongClipMatch?> match(String song, String clip) async {
    compared.add((song, clip));
    return matches[compared.length - 1];
  }
}
