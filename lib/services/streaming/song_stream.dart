import 'package:flutter/foundation.dart';
import 'package:mornye/utils/audio_format_utils.dart';
import 'package:mornye/utils/int_utils.dart';
import 'package:mornye/utils/string_utils.dart';
import 'package:mornye/utils/user_facing_error.dart';

/// Why a song could not be streamed.
enum SongStreamFailure {
  /// No installed and enabled extension streams.
  noProvider,

  /// The extension asks for its verification page first.
  verification,

  /// The extension asks for an account, or to sign in to it again.
  signIn,
  rateLimited,
  notFound,

  /// The device has no connection.
  offline,

  /// Nothing waits for the song any more.
  cancelled,
  other;

  /// Whether the user can clear it on the extension's own page.
  bool get needsAccount => this == verification || this == signIn;

  /// Whether it says something of the source and not only of this song, so
  /// the next song would meet it too.
  bool get isOfSource => switch (this) {
    verification || signIn || rateLimited || other => true,
    noProvider || notFound || offline || cancelled => false,
  };

  static final _accountText = RegExp(
    r'\b(?:sign|log)(?:ged)?[ -]?(?:in|on)\b|login required|unauthori[sz]ed',
  );

  /// The failure a backend [type] and its [message] stand for. [type] is
  /// one of the error types downloads use.
  static SongStreamFailure of(String type, [String message = '']) {
    switch (type.trim().toLowerCase()) {
      case 'no_stream_provider':
        return noProvider;
      case 'verification_required':
        return verification;
      case 'authentication_error' ||
          'provider_auth_failed' ||
          'request_auth_invalid' ||
          'provider_reauth_required':
        return signIn;
      case 'rate_limit' || 'rate_limited':
        return rateLimited;
      case 'not_found':
        return notFound;
      case 'cancelled':
        return cancelled;
    }
    final text = message.toLowerCase();
    if (text.contains('request cancelled')) return cancelled;
    if (text.contains('no_stream_provider')) return noProvider;
    if (text.contains('verification required') ||
        text.contains('verification_required')) {
      return verification;
    }
    if (isRateLimitMessage(message)) return rateLimited;
    if (text.contains('not found') ||
        text.contains('not_found') ||
        text.contains('different track') ||
        text.contains('no results')) {
      return notFound;
    }
    if (_accountText.hasMatch(text)) return signIn;
    return other;
  }
}

/// A source asked for a song and why it did not play from there.
@immutable
class SongStreamAttempt {
  const SongStreamAttempt(this.provider, this.reason);

  final String provider;
  final String reason;

  SongStreamFailure get failure => SongStreamFailure.of(reason, reason);

  static List<SongStreamAttempt> listFrom(Object? json) => [
    if (json is List)
      for (final entry in json)
        if (entry is Map)
          if (normalizeOptionalString('${entry['provider'] ?? ''}')
              case final provider?)
            SongStreamAttempt(provider, '${entry['reason'] ?? ''}'.trim()),
  ];

  @override
  bool operator ==(Object other) =>
      other is SongStreamAttempt &&
      other.provider == provider &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(provider, reason);

  @override
  String toString() => '$provider: $reason';
}

/// A song that no extension could stream. Its text is fit to show.
class SongStreamException implements Exception {
  const SongStreamException(
    this.failure, {
    this.message = '',
    this.provider = '',
    this.attempts = const [],
  });

  /// The failure in a `success: false` [reply].
  factory SongStreamException.fromReply(Map<String, dynamic> reply) {
    final message = '${reply['error'] ?? ''}'.trim();
    final attempts = SongStreamAttempt.listFrom(reply['attempts']);
    final provider = '${reply['provider'] ?? reply['service'] ?? ''}'.trim();
    return SongStreamException(
      SongStreamFailure.of('${reply['error_type'] ?? ''}', message),
      message: message,
      provider: provider.isNotEmpty
          ? provider
          : attempts.lastOrNull?.provider ?? '',
      attempts: attempts,
    );
  }

  final SongStreamFailure failure;

  /// What the extension or the app said, as it said it; may be empty.
  final String message;

  /// The source that failed, the last one asked; empty when none was.
  final String provider;
  final List<SongStreamAttempt> attempts;

  /// What an attempt that ended so says of itself.
  String get reason => switch (failure) {
    SongStreamFailure.verification => 'verification_required',
    SongStreamFailure.signIn => 'authentication_error',
    SongStreamFailure.rateLimited => 'rate_limited',
    SongStreamFailure.notFound => 'not_found',
    SongStreamFailure.cancelled => 'cancelled',
    _ => message,
  };

  @override
  String toString() => switch (failure) {
    SongStreamFailure.noProvider =>
      'No enabled extension can stream songs. Install or enable one first.',
    SongStreamFailure.verification =>
      'The source needs verification before it can stream.',
    SongStreamFailure.signIn =>
      'The source needs you to sign in before it can stream.',
    SongStreamFailure.rateLimited =>
      'The source is limiting requests. Try again in a moment.',
    SongStreamFailure.notFound => 'This song was not found on any source.',
    SongStreamFailure.offline => 'You are offline, so this song cannot stream.',
    SongStreamFailure.cancelled => 'The song was skipped before it started.',
    SongStreamFailure.other => userFacingErrorMessage(
      message,
      fallback: 'This song could not be streamed.',
    ),
  };
}

/// Where a song streams from now, as an extension or an account answered.
@immutable
class SongStream {
  const SongStream({
    required this.url,
    this.isHls = false,
    this.playlist,
    this.headers = const {},
    this.mimeType,
    this.container,
    this.codec,
    this.bitrate,
    this.sampleRate,
    this.bitDepth,
    this.duration,
    this.expiresAt,
    this.rangeBytes,
    this.provider = '',
    this.providerName = '',
    this.trackId = '',
    this.quality = '',
    this.qualityLabel,
    this.attempts = const [],
    this.playsOnly = false,
  });

  final Uri url;
  final bool isHls;

  /// The HLS playlist itself, when no host has one: the song came as a DASH
  /// manifest. [url] is then its first part.
  final String? playlist;

  /// What names the first playlist of an HLS song, apart from its parts.
  Uri get playlistUrl =>
      playlist == null ? url : url.replace(fragment: 'playlist');

  /// The request headers the media host needs.
  final Map<String, String> headers;
  final String? mimeType;

  /// The file kind without a dot, as in m4a, mp3, webm, ogg, flac or wav;
  /// null when neither the answer nor the address tells.
  final String? container;
  final String? codec;

  /// Bits per second.
  final int? bitrate;
  final int? sampleRate;
  final int? bitDepth;
  final Duration? duration;

  /// When [url] stops working; null when unknown.
  final DateTime? expiresAt;

  /// The most bytes the host answers one request with.
  final int? rangeBytes;

  /// The id and shown name of the source that found it.
  final String provider;
  final String providerName;

  /// The song's id in that source.
  final String trackId;

  /// The quality option used, and the short label of what it gave.
  final String quality;
  final String? qualityLabel;

  /// The sources asked before [provider] and why each failed.
  final List<SongStreamAttempt> attempts;

  /// Whether the song may only be played, so no copy of it is kept.
  final bool playsOnly;

  /// The same stream, found after the [attempts] of other sources.
  SongStream after(List<SongStreamAttempt> attempts) => SongStream(
    url: url,
    isHls: isHls,
    playlist: playlist,
    headers: headers,
    mimeType: mimeType,
    container: container,
    codec: codec,
    bitrate: bitrate,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    duration: duration,
    expiresAt: expiresAt,
    rangeBytes: rangeBytes,
    provider: provider,
    providerName: providerName,
    trackId: trackId,
    quality: quality,
    qualityLabel: qualityLabel,
    attempts: attempts,
    playsOnly: playsOnly,
  );

  /// Reads a `success: true` [reply]; throws [SongStreamException] when it
  /// holds no address to open.
  factory SongStream.fromReply(
    Map<String, dynamic> reply, {
    required DateTime now,
  }) {
    final stream = reply['stream'];
    final fields = stream is Map
        ? Map<String, dynamic>.from(stream)
        : const <String, dynamic>{};
    final provider = '${reply['provider'] ?? ''}'.trim();
    final attempts = SongStreamAttempt.listFrom(reply['attempts']);
    final url = Uri.tryParse('${fields['url'] ?? ''}'.trim());
    if (url == null ||
        !(url.isScheme('https') || url.isScheme('http')) ||
        url.host.isEmpty) {
      throw SongStreamException(
        SongStreamFailure.notFound,
        message: 'The extension returned no address.',
        provider: provider,
        attempts: attempts,
      );
    }
    String? text(String key) =>
        normalizeOptionalString(fields[key]?.toString());
    final mime = text('mime_type')?.toLowerCase();
    final isHls =
        text('protocol')?.toLowerCase() == 'hls' ||
        text('container')?.toLowerCase() == 'hls' ||
        _hlsTypes.contains(mime?.split(';').first.trim());
    final expiry = readPositiveInt(fields['expires_at']);
    final expiresAt = expiry == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(expiry);
    final milliseconds = readPositiveInt(fields['duration_ms']);
    final headers = fields['headers'];
    return SongStream(
      url: url,
      isHls: isHls,
      // As it came: it holds addresses, line by line.
      playlist: switch (fields['playlist']) {
        final String playlist when isHls && playlist.isNotEmpty => playlist,
        _ => null,
      },
      headers: {
        if (headers is Map)
          for (final entry in headers.entries)
            if (entry.value != null) '${entry.key}': '${entry.value}',
      },
      mimeType: mime,
      container: isHls ? null : _container(text('container'), mime, url),
      codec: text('codec') ?? _codecIn(mime),
      bitrate: readPositiveInt(fields['bitrate']),
      sampleRate: readPositiveInt(fields['sample_rate']),
      bitDepth: readPositiveInt(fields['bit_depth']),
      duration: milliseconds == null
          ? null
          : Duration(milliseconds: milliseconds),
      // One that has passed on arrival would have every request ask again;
      // the host tells when the address stops working.
      expiresAt: expiresAt != null && expiresAt.isAfter(now) ? expiresAt : null,
      rangeBytes: readPositiveInt(fields['range_bytes']),
      provider: provider,
      providerName:
          normalizeOptionalString('${reply['provider_name'] ?? ''}') ??
          provider,
      trackId: '${reply['track_id'] ?? ''}'.trim(),
      quality: '${reply['quality'] ?? ''}'.trim(),
      qualityLabel: text('quality'),
      attempts: attempts,
    );
  }

  static const _hlsTypes = {
    'application/vnd.apple.mpegurl',
    'application/x-mpegurl',
    'audio/mpegurl',
    'audio/x-mpegurl',
  };

  static const _containerTypes = {
    'm4a': 'audio/mp4',
    'mp3': 'audio/mpeg',
    'webm': 'audio/webm',
    'ogg': 'audio/ogg',
    'flac': 'audio/flac',
    'wav': 'audio/wav',
    'aac': 'audio/aac',
  };

  /// The container [name], [mime] or the end of [url] names, in the words
  /// of [_containerTypes].
  static String? _container(String? name, String? mime, Uri url) {
    final type = mime?.split(';').first.trim() ?? '';
    String? known(String? value) =>
        switch (value?.toLowerCase().replaceFirst(RegExp(r'^\.'), '')) {
          'm4a' || 'mp4' || 'm4b' => 'm4a',
          'mp3' || 'mpeg' => 'mp3',
          'webm' || 'weba' => 'webm',
          // Opus names a codec, which either container holds.
          'opus' => type.endsWith('/webm') ? 'webm' : 'ogg',
          'ogg' || 'oga' => 'ogg',
          'flac' || 'x-flac' => 'flac',
          'wav' || 'wave' || 'x-wav' || 'vnd.wave' => 'wav',
          'aac' || 'aacp' => 'aac',
          _ => null,
        };
    return known(name) ??
        (type.contains('/') ? known(type.split('/').last) : null) ??
        known(fileExtension(url.path));
  }

  static String? _codecIn(String? mime) => mime == null
      ? null
      : RegExp(
          r'codecs="?([^",;]+)',
        ).firstMatch(mime)?.group(1)?.trim().split('.').first;

  /// The media type engines are told, null to pass on what the host says.
  String? get contentType =>
      _containerTypes[container] ??
      switch (mimeType?.split(';').first.trim()) {
        final type? when type.startsWith('audio/') => type,
        _ => null,
      };

  /// Whether [url] has stopped working, or will within [margin].
  bool expires(DateTime now, [Duration margin = Duration.zero]) =>
      expiresAt?.isBefore(now.add(margin)) ?? false;

  /// What plays, as the player's items carry the facts of a file. The bit
  /// rate of those is in kb/s.
  Map<String, Object> get audioDetails => {
    'format': ?(codec ?? container),
    if (bitrate != null && bitrate! >= 1000) 'bitrate': bitrate! ~/ 1000,
    'sample_rate': ?sampleRate,
    'bit_depth': ?bitDepth,
  };
}

/// Where the song playing streams from, as its media item carries it for the
/// screens that say so and why.
@immutable
class SongStreamInfo {
  const SongStreamInfo({
    required this.provider,
    required this.providerName,
    this.quality = '',
    this.qualityLabel,
    this.container,
    this.codec,
    this.attempts = const [],
  });

  SongStreamInfo.of(SongStream stream)
    : provider = stream.provider,
      providerName = stream.providerName,
      quality = stream.quality,
      qualityLabel = stream.qualityLabel,
      container = stream.isHls ? 'hls' : stream.container,
      codec = stream.codec,
      attempts = stream.attempts;

  /// The entry of a media item's extras that holds [toJson].
  static const key = 'songStream';

  /// Reads the [extras] of a media item; null for a song that plays from
  /// a file or has not started.
  static SongStreamInfo? from(Map<String, dynamic>? extras) {
    final json = extras?[key];
    if (json is! Map) return null;
    String? text(String key) => normalizeOptionalString(json[key]?.toString());
    final provider = text('provider') ?? '';
    return SongStreamInfo(
      provider: provider,
      providerName: text('providerName') ?? provider,
      quality: text('quality') ?? '',
      qualityLabel: text('qualityLabel'),
      container: text('container'),
      codec: text('codec'),
      attempts: SongStreamAttempt.listFrom(json['attempts']),
    );
  }

  /// The extension's id and shown name.
  final String provider;
  final String providerName;

  /// The quality option asked for, and the label of what came.
  final String quality;
  final String? qualityLabel;

  /// The file kind, `hls` for a playlist.
  final String? container;
  final String? codec;

  /// The sources asked before [provider] and why each failed.
  final List<SongStreamAttempt> attempts;

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'providerName': providerName,
    if (quality.isNotEmpty) 'quality': quality,
    'qualityLabel': ?qualityLabel,
    'container': ?container,
    'codec': ?codec,
    if (attempts.isNotEmpty)
      'attempts': [
        for (final attempt in attempts)
          {'provider': attempt.provider, 'reason': attempt.reason},
      ],
  };
}
