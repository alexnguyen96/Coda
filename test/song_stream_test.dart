import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/streaming/song_stream.dart';

void main() {
  final now = DateTime(2026);
  SongStream read(Map<String, dynamic> stream, [Map<String, dynamic>? more]) =>
      SongStream.fromReply({
        'success': true,
        'provider': 'fixture',
        'provider_name': 'Fixture',
        'track_id': '7',
        'quality': 'high',
        'stream': {'url': 'https://media.example.invalid/x', ...stream},
        ...?more,
      }, now: now);

  test('reads every field of an answer', () {
    final expires = now.add(const Duration(hours: 1));
    final stream = read(
      {
        'headers': {'X-Key': 'k', 'X-None': null, 'X-Number': 3},
        'mime_type': 'audio/webm; codecs="opus"',
        'container': 'webm',
        'bitrate': 160000,
        'sample_rate': 48000,
        'bit_depth': 16,
        'duration_ms': 1500,
        'expires_at': expires.millisecondsSinceEpoch,
        'range_bytes': 65536,
        'quality': 'Opus 160',
      },
      {
        'attempts': [
          {'provider': 'other', 'reason': 'not_found'},
          {'provider': '', 'reason': 'dropped'},
          'dropped',
        ],
      },
    );
    expect(stream.headers, {'X-Key': 'k', 'X-Number': '3'});
    expect(stream.container, 'webm');
    expect(stream.codec, 'opus');
    expect(stream.contentType, 'audio/webm');
    expect(stream.duration, const Duration(milliseconds: 1500));
    expect(stream.expiresAt, expires);
    expect(stream.rangeBytes, 65536);
    expect(stream.provider, 'fixture');
    expect(stream.providerName, 'Fixture');
    expect(stream.trackId, '7');
    expect(stream.quality, 'high');
    expect(stream.qualityLabel, 'Opus 160');
    expect(stream.attempts, const [SongStreamAttempt('other', 'not_found')]);
    expect(stream.audioDetails, {
      'format': 'opus',
      'bitrate': 160,
      'sample_rate': 48000,
      'bit_depth': 16,
    });
  });

  test('the container comes from the answer, its type or its address', () {
    String? container(Map<String, dynamic> stream) => read(stream).container;
    expect(container({'container': '.MP4'}), 'm4a');
    expect(container({'container': 'opus'}), 'ogg');
    expect(container({'container': 'opus', 'mime_type': 'audio/webm'}), 'webm');
    expect(container({'mime_type': 'audio/mpeg'}), 'mp3');
    expect(container({'mime_type': 'audio/x-flac'}), 'flac');
    expect(container({'url': 'https://a.example.invalid/s.mp3?k=1.x'}), 'mp3');
    expect(container({'mime_type': 'application/octet-stream'}), isNull);
    expect(read({'mime_type': 'audio/amr'}).contentType, 'audio/amr');
  });

  test('a playlist is told by its protocol or type', () {
    expect(read({'protocol': 'hls'}).isHls, isTrue);
    expect(read({'mime_type': 'application/vnd.apple.mpegurl'}).isHls, isTrue);
    expect(read({'protocol': 'progressive'}).isHls, isFalse);
    const playlist = '#EXTM3U\n#EXTINF:4,\nhttps://media.example.invalid/1\n';
    final own = read({'protocol': 'hls', 'playlist': playlist});
    expect(own.playlist, playlist);
    expect(own.playlistUrl, isNot(own.url));
    expect(read({'protocol': 'hls'}).playlistUrl, own.url);
    expect(read({'playlist': playlist}).playlist, isNull);
  });

  test('an expiry that has passed on arrival is not believed', () {
    final stream = read({
      'expires_at': now
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch,
    });
    expect(stream.expiresAt, isNull);
    expect(stream.expires(now), isFalse);
  });

  test('an answer without an address is a failure', () {
    for (final url in ['', 'file:///x', 'https://', null]) {
      expect(
        () => read({'url': url}),
        throwsA(isA<SongStreamException>()),
        reason: '$url',
      );
    }
  });

  test('failures read as sentences', () {
    for (final failure in SongStreamFailure.values) {
      final text = '${SongStreamException(failure)}';
      expect(text, endsWith('.'), reason: failure.name);
      expect(text, isNot(contains('Exception')));
    }
    expect(
      '${const SongStreamException(SongStreamFailure.other, message: 'The host is closed.')}',
      'The host is closed.',
    );
  });
}
