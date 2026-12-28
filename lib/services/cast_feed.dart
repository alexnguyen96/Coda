import 'dart:io';

import 'package:mornye/services/ffmpeg_models.dart';
import 'package:mornye/services/ffmpeg_support.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('CastFeed');

/// The FFmpeg command that decodes [url] from [position] on and writes it to
/// [address] as the Rust sender takes it: 16-bit stereo at 44.1 kHz.
List<String> castFeedArguments({
  required String url,
  required String address,
  required Duration position,
}) => [
  '-hide_banner',
  '-loglevel',
  'error',
  '-nostdin',
  if (position > Duration.zero) ...[
    '-ss',
    (position.inMilliseconds / 1000).toStringAsFixed(3),
  ],
  '-i',
  url,
  '-map',
  '0:a:0',
  // Leaves 16-bit songs as they are and rounds finer ones off without steps.
  '-af',
  'aresample=osr=44100:osf=s16:dither_method=triangular',
  '-ac',
  '2',
  '-f',
  's16le',
  address,
];

/// Decodes a song for a receiver that is sent sound instead of a file, as the
/// Rust sender's `castFeed` event asks. A song that is no longer wanted ends
/// by itself: the sender closes the connection FFmpeg writes to.
Future<void> feedCast(
  Map<Object?, Object?> wish, {
  Future<FFmpegResult> Function(List<String>)? execute,
}) async {
  final url = wish['url'], address = wish['address'];
  if (url is! String || address is! String) return;
  final milliseconds = (wish['position'] as num?)?.toInt() ?? 0;
  final result = await FFmpegExecution.arguments(
    castFeedArguments(
      url: url,
      address: address,
      position: Duration(milliseconds: milliseconds),
    ),
    execute: execute,
  );
  if (result.success) return;
  final to = Uri.tryParse(address);
  if (to == null) return;
  try {
    // One that never opened the song leaves the sender waiting. A visit that
    // brings nothing tells it that there is nothing.
    final visit = await Socket.connect(
      to.host,
      to.port,
      timeout: const Duration(seconds: 2),
    );
    visit.destroy();
    _log.w('Could not decode the song (${result.returnCode})');
  } on SocketException {
    // The sender had the song, or wants another by now.
  }
}
