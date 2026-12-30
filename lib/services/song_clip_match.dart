import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:mornye/models/song_clip.dart';
import 'package:mornye/services/audio_analysis_jobs.dart';
import 'package:mornye/services/ffmpeg_support.dart';
import 'package:mornye/services/network_audio_analysis_input.dart';
import 'package:mornye/services/pcm_analysis.dart';
import 'package:mornye/services/song_feature_analyzer.dart';
import 'package:mornye/utils/logger.dart';

/// How well a clip's sound is the song's.
class SongClipMatch {
  const SongClipMatch(this.map, this.found);

  final SongClipMap map;

  /// The share of the song that is in the clip, 0 to 1.
  final double found;

  /// Whether it is this recording. Another version of the song shares next
  /// to nothing with it, and a clip leaves out a verse at most.
  bool get fits => found >= .5 && map.parts.isNotEmpty;
}

/// Lines a song up with the sound of its clip. Both are decoded to small mono
/// files that are deleted at once.
class SongClipMatcher {
  SongClipMatcher({
    AudioAnalysisJobs<bool>? jobs,
    NetworkAudioAnalysisInput? network,
    Future<Directory> Function()? temporaryDirectory,
  }) : _jobs =
           jobs ??
           AudioAnalysisJobs<bool>(
             start: (arguments) => SongFeatureAnalyzer.startWindow(
               arguments,
               timeout: const Duration(seconds: 60),
             ),
             cancel: FFmpegExecution.cancel,
           ),
       _network = network ?? NetworkAudioAnalysisInput(),
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  static const _sampleRate = 11025;

  /// The native side takes no more than this.
  static const _maxSeconds = 20 * 60 - 1;
  static final _log = AppLogger('SongClipMatcher');

  final AudioAnalysisJobs<bool> _jobs;
  final NetworkAudioAnalysisInput _network;
  final Future<Directory> Function() _temporaryDirectory;
  final _native = NativeAnalysisRequests();
  int _generation = 0;

  /// Stops what runs; its [match] ends with null.
  void cancel() {
    _generation++;
    _jobs.invalidate();
    _native.cancel();
    _network.cancel();
  }

  /// Compares [song], a file, a document or an address of this device, with
  /// the clip's sound at [clip]. Null when either cannot be read.
  Future<SongClipMatch?> match(String song, String clip) async {
    final generation = _generation;
    bool stopped() => generation != _generation;
    Directory? work;
    try {
      work = await (await _temporaryDirectory()).createTemp('song-clip-');
      final songPcm = p.join(work.path, 'song.pcm');
      final clipPcm = p.join(work.path, 'clip.pcm');
      Future<bool> decode(String input, String output) => _jobs.decodeMonoPcm(
        input,
        output,
        seconds: _maxSeconds,
        sampleRate: _sampleRate,
      );
      final songRead = NetworkAudioAnalysisInput.isNetwork(song)
          ? await _network.withFile(song, (path) => decode(path, songPcm))
          : await decode(song, songPcm);
      if (stopped() || !songRead) return null;
      if (!await decode(clip, clipPcm) || stopped()) return null;
      final result = await _native.run('song-clip-${work.path}', {
        'operation': 'map_soundtrack',
        'song': songPcm,
        'clip': clipPcm,
      });
      if (stopped()) return null;
      final parts = result['parts'];
      final map = SongClipMap.fromJson([
        if (parts is List)
          for (final part in parts)
            if (part is Map)
              [part['song_ms'], part['clip_ms'], part['length_ms']],
      ]);
      final found = result['matched'];
      return SongClipMatch(
        map ?? const SongClipMap([]),
        found is num ? found.toDouble() : 0,
      );
    } on AudioAnalysisCancelled {
      return null;
    } on Object catch (error) {
      if (!stopped()) {
        _log.w('A clip could not be compared (${error.runtimeType})');
      }
      return null;
    } finally {
      try {
        await work?.delete(recursive: true);
      } on FileSystemException {
        // The system clears the temporary directory.
      }
    }
  }
}
