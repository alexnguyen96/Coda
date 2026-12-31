import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/music_player_runtime.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/stream_gateway.dart';
import 'package:mornye/services/streaming/icy.dart';
import 'package:mornye/services/streaming/open_http.dart';
import 'package:mornye/services/streaming/song_copies.dart';
import 'package:mornye/services/streaming/song_fetcher.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';
import 'package:mornye/services/streaming/stream_playlist.dart';
import 'package:mornye/services/streaming/stream_relay.dart';
import 'package:mornye/services/streaming/stream_resolver.dart';

/// What a station link turned out to be, for the screen that adds one.
sealed class StreamProbe {
  const StreamProbe();
}

/// Audio that plays as it comes, with what its ICY headers say.
final class AudioStreamProbe extends StreamProbe {
  const AudioStreamProbe({
    required this.url,
    required this.finalUrl,
    required this.contentType,
    this.icy = const IcyHeaders(),
  });

  final Uri url;
  final Uri finalUrl;

  /// The media type the relay serves it as.
  final String contentType;
  final IcyHeaders icy;

  String? get name => icy.name;
  int? get bitrate => icy.bitrate;
  String? get genre => icy.genre;
  String? get description => icy.description;
}

final class HlsStreamProbe extends StreamProbe {
  const HlsStreamProbe({required this.url, required this.finalUrl});

  final Uri url;
  final Uri finalUrl;
}

/// A playlist, with the streams it names and the first that answered.
final class PlaylistStreamProbe extends StreamProbe {
  const PlaylistStreamProbe({
    required this.url,
    required this.format,
    required this.candidates,
    this.first,
  });

  final Uri url;
  final StreamPlaylistFormat? format;
  final List<StreamCandidate> candidates;

  /// The first entry that resolved to audio or HLS; null when none did.
  final StreamProbe? first;
}

final class FailedStreamProbe extends StreamProbe {
  const FailedStreamProbe(this.error);

  final StreamOpenException error;
}

/// The [StreamGateway] the app installs: every catalog song, every station
/// and every streamed episode on plain http goes through the loopback
/// [StreamRelay]; https episodes and https HLS stations reach the engine as
/// they are.
class RelayStreamGateway implements SongStreamGateway {
  RelayStreamGateway({
    OpenHttp? http,
    StreamRelay? relay,
    StreamResolver? resolver,
    SongStreamResolver? songs,
    SongCopies? copies,
  }) : this._(http ?? OpenHttp(), relay, resolver, songs, copies);

  RelayStreamGateway._(
    OpenHttp http,
    StreamRelay? relay,
    StreamResolver? resolver,
    SongStreamResolver? songs,
    SongCopies? copies,
  ) : _http = http,
      _relay = relay ?? StreamRelay(http: http),
      _resolver = resolver ?? StreamResolver(http: http),
      songs = songs ?? SongStreamResolver.instance,
      copies = copies ?? SongCopies.instance;

  late final _fetcher = SongFetcher(
    relay: _relay,
    copies: copies,
    songs: songs,
    plan: _planFor,
  );

  static RelayStreamGateway? _installed;

  /// Makes one shared gateway the one the player uses.
  static RelayStreamGateway install() {
    final gateway = _installed ??= RelayStreamGateway();
    PlaybackDependencies.appStreamGateway = gateway;
    return gateway;
  }

  static const _redirectProbeTimeout = Duration(seconds: 8);

  final OpenHttp _http;
  final StreamRelay _relay;
  final StreamResolver _resolver;

  /// Finds where catalog songs stream from.
  final SongStreamResolver songs;

  /// The songs kept since they streamed.
  final SongCopies copies;

  /// The songs the player waits for, not those found ahead of time.
  static const _player = Object();

  /// Throws [StreamOpenException] when a station link leads nowhere
  /// playable, and [SongStreamException] when no extension has a catalog
  /// song. Episodes never throw: when their redirects cannot be read the
  /// engine gets the address as it is (through the relay for http).
  @override
  Future<String> open(PlayableMedia media) async {
    if (media.isStreamed) return (await _openSong(media)).toString();
    final url = _webUrl(media.source);
    if (url == null) return media.source;
    switch (media.kind) {
      case MediaKind.radio:
        final stream = await _resolver.resolve(url);
        if (stream.isHls) {
          if (stream.finalUrl.scheme == 'https') {
            await _relay.close(media.id);
            return stream.finalUrl.toString();
          }
          return (await _relay.openHls(media.id, stream.finalUrl)).toString();
        }
        return (await _relay.openLive(media.id, stream)).toString();
      case MediaKind.episode:
        final target = await _redirectTarget(url);
        if (target.scheme == 'https') {
          await _relay.close(media.id);
          return target.toString();
        }
        return (await _relay.openFile(media.id, target)).toString();
      case MediaKind.song || MediaKind.book:
        return media.source;
    }
  }

  Future<Uri> _openSong(PlayableMedia media) async {
    final plan = await _planFor(media);
    if (plan != null) {
      final copy = await copies.find(media.source, plan: plan);
      if (copy != null) return _relay.openCopy(media.id, copy);
    }
    final SongStream stream;
    try {
      stream = await songs.resolve(media, owner: _player);
    } on SongStreamException catch (error) {
      if (error.failure == SongStreamFailure.cancelled) rethrow;
      final copy = await copies.find(media.source);
      if (copy == null) rethrow;
      return _relay.openCopy(media.id, copy);
    }
    if (_fetcher.take(media.source, stream) case final fetch?) {
      return _relay.openFetched(fetch);
    }
    return _relay.openSong(
      media.id,
      stream,
      renew: (refused) => songs.renew(media, refused),
      keep: plan == null
          ? null
          : copies.write(media.source, stream, plan.quality),
    );
  }

  /// How [media] is asked for; null while no copies are kept, or when it
  /// cannot be asked for.
  Future<SongStreamPlan?> _planFor(PlayableMedia media) async {
    if (copies.maxBytes <= 0) return null;
    try {
      return await songs.plan(media);
    } on SongStreamException {
      return null;
    }
  }

  @override
  Future<void> close(String mediaId) => _relay.close(mediaId);

  @override
  ValueListenable<LiveStreamInfo?> get live => _relay.live;

  @override
  set casting(bool value) => songs.casting = value;

  int _ahead = 0;

  @override
  int get songsAhead => max(copies.ahead, 1);

  @override
  void prepareAhead(List<PlayableMedia> songs) {
    final asked = ++_ahead;
    if (songs.any((song) => copies.holds(song.source))) {
      unawaited(_prepareMissing(songs, () => asked == _ahead));
    } else {
      _prepare(songs);
    }
  }

  void _prepare(List<PlayableMedia> songs) {
    this.songs.prepare(songs);
    _fetcher.want(songs);
  }

  /// Looks up those of [songs] no copy plays for.
  Future<void> _prepareMissing(
    List<PlayableMedia> songs,
    bool Function() current,
  ) async {
    final missing = <PlayableMedia>[];
    for (final song in songs) {
      final plan = await _planFor(song);
      if (plan == null || await copies.find(song.source, plan: plan) == null) {
        missing.add(song);
      }
    }
    if (current()) _prepare(missing);
  }

  @override
  void abandon({String? keep}) => songs.release(
    // A playing song's address is found again in the name of the old one.
    (owner, media) =>
        (identical(owner, _player) || owner is SongStream) && media.id != keep,
  );

  @override
  SongStream? songAt(String address) => _relay.songAt(address);

  @override
  String? fileAt(String address) => _relay.copyAt(address)?.file.path;

  @override
  bool arriving(PlayableMedia song) =>
      !copies.holds(song.source) && _fetcher.reads(song.source);

  @override
  void reject(String address) {
    if (_relay.copyAt(address) case final copy?) {
      unawaited(copies.remove(copy.source));
    }
    if (_relay.isCopy(address)) return;
    if (_relay.songAt(address) case final stream?) songs.reject(stream);
  }

  @override
  Future<bool> lost(String address) async =>
      StreamRelay.isRelayAddress(address) && !await _relay.reaches(address);

  /// Reads what a station link is without starting a session.
  Future<StreamProbe> probe(Uri url) async {
    try {
      final inspection = await _resolver.inspect(url);
      final resource = inspection.resource;
      switch (resource.kind) {
        case StreamResourceKind.audio:
          return AudioStreamProbe(
            url: url,
            finalUrl: inspection.finalUrl,
            contentType: StreamPlaylists.audioContentType(
              inspection.contentType,
              inspection.head,
            ),
            icy: inspection.icy,
          );
        case StreamResourceKind.hls:
          return HlsStreamProbe(url: url, finalUrl: inspection.finalUrl);
        case StreamResourceKind.unknown:
          return FailedStreamProbe(
            StreamOpenException(StreamOpenFailure.notAudio, url: url),
          );
        case StreamResourceKind.playlist:
          if (resource.candidates.isEmpty) {
            return FailedStreamProbe(
              StreamOpenException(StreamOpenFailure.emptyPlaylist, url: url),
            );
          }
          StreamProbe? first;
          try {
            final stream = await _resolver.resolve(url);
            first = stream.isHls
                ? HlsStreamProbe(url: stream.url, finalUrl: stream.finalUrl)
                : AudioStreamProbe(
                    url: stream.url,
                    finalUrl: stream.finalUrl,
                    contentType: stream.contentType,
                    icy: stream.icy,
                  );
          } on StreamOpenException {
            first = null;
          }
          return PlaylistStreamProbe(
            url: url,
            format: resource.format,
            candidates: resource.candidates,
            first: first,
          );
      }
    } on StreamOpenException catch (error) {
      return FailedStreamProbe(error);
    }
  }

  /// Ends every session.
  Future<void> dispose() {
    _fetcher.want(const []);
    return _relay.dispose();
  }

  static Uri? _webUrl(String source) {
    final url = Uri.tryParse(source.trim());
    if (url == null || url.host.isEmpty) return null;
    final scheme = url.scheme.toLowerCase();
    if (scheme == 'icy' || scheme == 'icyx') return url.replace(scheme: 'http');
    return scheme == 'http' || scheme == 'https' ? url : null;
  }

  /// Where [url] leads after redirects: a `HEAD`, or a one-byte `GET` for
  /// servers that refuse `HEAD`; [url] itself when neither answers.
  Future<Uri> _redirectTarget(Uri url) async {
    try {
      final response = await _http.head(url, timeout: _redirectProbeTimeout);
      await response.close();
      if (response.isSuccess) return response.finalUrl;
    } on OpenHttpException {
      // Some servers drop HEAD outright; the GET below decides.
    }
    try {
      final response = await _http.get(
        url,
        headers: const {'Range': 'bytes=0-0'},
        timeout: _redirectProbeTimeout,
      );
      await response.close();
      if (response.isSuccess) return response.finalUrl;
    } on OpenHttpException {
      // The engine reports the failure when it opens the address.
    }
    return url;
  }
}
