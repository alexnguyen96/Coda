import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/connectivity_monitor.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/streaming/song_account.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SongStreams');

/// The settings and extensions a song is asked for with.
typedef SongStreamContext = ({AppSettings settings, ExtensionState extensions});

/// The quality option and the source wanted for one song: an extension, or an
/// account. An empty quality is the first an extension offers, its best one;
/// without a provider the order of downloads decides.
typedef SongStreamChoice = ({String quality, String? provider});

/// The quality a song is asked for in, and the sources, the first asked
/// first.
typedef SongStreamPlan = ({String quality, List<String> providers});

/// Finds where songs stream from: one question per song however many ask,
/// answers kept while they work, and a source that just failed asked last.
class SongStreamResolver {
  SongStreamResolver({
    Future<Map<String, dynamic>> Function(
          Map<String, dynamic> request,
          String requestId,
        )
        ask =
        _askBackend,
    Future<void> Function(String requestId) cancel =
        PlatformBridge.cancelExtensionRequest,
    Future<bool> Function() isOffline = _deviceOffline,
    bool? isIOS,
    DateTime Function()? now,
  }) : _ask = ask,
       _cancel = cancel,
       _isOffline = isOffline,
       isIOS = isIOS ?? Platform.isIOS,
       _now = now ?? DateTime.now;

  /// The one the app plays with.
  static final instance = SongStreamResolver();

  /// Answers are kept this long when the extension does not say how long
  /// they work.
  static const unknownLife = Duration(minutes: 20);

  /// How long before its expiry an answer is asked for again.
  static const expiryMargin = Duration(minutes: 1);

  /// How long a source that failed is passed over.
  static const cooldown = Duration(seconds: 60);

  static const _keptAnswers = 64;

  final Future<Map<String, dynamic>> Function(
    Map<String, dynamic> request,
    String requestId,
  )
  _ask;
  final Future<void> Function(String requestId) _cancel;
  final Future<bool> Function() _isOffline;
  final DateTime Function() _now;

  /// Which containers the player opens ([songStreamContainers]).
  final bool isIOS;

  /// Whether a cast device plays, which takes no playlists.
  bool casting = false;

  /// The quality and extension for a song, asked each time one is resolved.
  FutureOr<SongStreamChoice> Function(PlayableMedia media) choose = (_) =>
      (quality: '', provider: null);

  /// The linked accounts songs play with, asked each time one is resolved.
  FutureOr<List<SongAccount>> Function() accounts = () => const [];

  Future<SongStreamContext> Function()? _context;
  final _answers = <String, ({SongStream stream, DateTime until})>{};
  final _flights = <String, _Flight>{};
  final _refused = <String>{};
  final _cooling = <String, DateTime>{};

  /// Songs are asked for with what [context] reads, until the returned
  /// function runs or another one connects.
  void Function() connect(Future<SongStreamContext> Function() context) {
    _context = context;
    return () {
      if (identical(_context, context)) _context = null;
    };
  }

  /// Where [media] streams from. The same song asked for twice waits for one
  /// answer. [owner] is who waits: [release] with it gives up. [refresh]
  /// takes no kept answer. Throws [SongStreamException].
  Future<SongStream> resolve(
    PlayableMedia media, {
    required Object owner,
    bool refresh = false,
  }) async {
    final lookup = _Lookup(media, owner);
    _lookups.add(lookup);
    try {
      return await _resolve(lookup, refresh: refresh);
    } finally {
      _lookups.remove(lookup);
    }
  }

  final _lookups = <_Lookup>{};

  Future<SongStream> _resolve(_Lookup lookup, {required bool refresh}) async {
    final media = lookup.media;
    final (route, key) = await _request(media);
    lookup.check();
    final force = refresh || _refused.contains(key);
    if (!force) {
      final kept = _kept(key);
      if (kept != null) return kept;
    }
    return _join(key, lookup, force: force, route: route);
  }

  /// The address of [media] once its host refused [refused]: from the same
  /// source in the same quality, as only that is the same file.
  Future<SongStream> renew(PlayableMedia media, SongStream refused) async {
    final lookup = _Lookup(media, refused);
    _lookups.add(lookup);
    try {
      final (route, _) = await _request(
        media,
        only: refused.provider,
        quality: refused.quality,
      );
      lookup.check();
      final fresh = await _join(
        'renew ${refused.provider} ${refused.quality} ${media.source}',
        lookup,
        force: true,
        keep: false,
        route: route,
      );
      // Another song entry waiting on the refused address gets the new one.
      for (final entry in _answers.entries.toList()) {
        if (identical(entry.value.stream, refused)) _keep(entry.key, fresh);
      }
      return fresh;
    } finally {
      _lookups.remove(lookup);
    }
  }

  /// How [media] is asked for now, whatever failed lately. Throws
  /// [SongStreamException] when nothing streams.
  Future<SongStreamPlan> plan(PlayableMedia media) async {
    final (build, choice) = await _builder(media);
    return (quality: choice.quality, providers: _usual(build).providers);
  }

  /// The request in the usual order. Kept answers belong to it, whatever
  /// rests now.
  static SongStreamRoute _usual(_Build build) =>
      build(const {}) ??
      (throw const SongStreamException(SongStreamFailure.noProvider));

  Future<(_Build, SongStreamChoice)> _builder(
    PlayableMedia media, {
    String? only,
    String? quality,
  }) async {
    final read = _context;
    if (read == null) {
      throw const SongStreamException(
        SongStreamFailure.other,
        message: 'Open the app to stream this song.',
      );
    }
    final (:settings, :extensions) = await read();
    final choice = quality != null
        ? (quality: quality, provider: only)
        : await choose(media);
    final accounts = await this.accounts();
    if (accounts.where((one) => one.id == only).firstOrNull case final one?) {
      final route = SongStreamRoute(before: [one], quality: choice.quality);
      return ((_) => route, choice);
    }
    return (
      (Set<String> resting) => SongStreamRoute.of(
        only == null ? accounts : const [],
        request: SongStreamRequest.of(
          media,
          settings: settings,
          extensions: extensions,
          containers: songStreamContainers(isIOS: isIOS, casting: casting),
          quality: choice.quality,
          provider: choice.provider,
          only: only != null,
          resting: resting,
        ),
        quality: choice.quality,
        chose: choice.provider,
        fallback: settings.autoFallback,
        resting: resting,
      ),
      choice,
    );
  }

  Future<(SongStreamRoute, String)> _request(
    PlayableMedia media, {
    String? only,
    String? quality,
  }) async {
    final (build, choice) = await _builder(media, only: only, quality: quality);
    final usual = _usual(build);
    final key = [
      media.source,
      choice.quality,
      usual.providers.join(','),
      if (casting) 'cast',
    ].join('\n');
    final resting = _resting();
    return (
      resting.isEmpty || only != null ? usual : build(resting) ?? usual,
      key,
    );
  }

  Set<String> _resting() {
    final now = _now();
    _cooling.removeWhere((_, until) => !until.isAfter(now));
    return _cooling.keys.toSet();
  }

  SongStream? _kept(String key) {
    final kept = _answers[key];
    if (kept == null) return null;
    if (!kept.until.isAfter(_now())) {
      _answers.remove(key);
      return null;
    }
    // The songs played last are kept longest.
    _answers
      ..remove(key)
      ..[key] = kept;
    return kept.stream;
  }

  void _keep(String key, SongStream stream) {
    final until =
        stream.expiresAt?.subtract(expiryMargin) ?? _now().add(unknownLife);
    _answers.remove(key);
    if (!until.isAfter(_now())) return;
    _answers[key] = (stream: stream, until: until);
    if (_answers.length > _keptAnswers) _answers.remove(_answers.keys.first);
  }

  Future<SongStream> _join(
    String key,
    _Lookup lookup, {
    required bool force,
    required SongStreamRoute route,
    bool keep = true,
  }) {
    var flight = _flights[key];
    // An answer that may come from the extension's own cache is no use to
    // someone who had it refused.
    if (flight == null || (force && !flight.force)) {
      flight = _Flight(
        lookup.media,
        PlatformBridge.newStreamRequestId(route.providers.first),
        force: force,
      );
      _flights[key] = flight;
      unawaited(_fly(key, flight, route, keep: keep));
    }
    flight.lookups.add(lookup);
    lookup.flight = flight;
    return flight.answer.future;
  }

  /// Asks the sources of [route] in turn, until one has the song or nobody
  /// waits for it any more.
  Future<void> _fly(
    String key,
    _Flight flight,
    SongStreamRoute route, {
    required bool keep,
  }) async {
    final turns = <_Turn>[
      for (final account in route.before) _askAccount(account, flight, route),
      if (route.request case final request?) _askExtensions(request, flight),
      for (final account in route.after) _askAccount(account, flight, route),
    ];
    SongStream? stream;
    SongStreamException? failure;
    final failed = <SongStreamAttempt>[];
    for (final turn in turns) {
      flight.cancel = turn.cancel;
      try {
        stream = await _open(turn.open);
        break;
      } on SongStreamException catch (error) {
        failure = error;
        failed.addAll(
          error.attempts.isNotEmpty || error.provider.isEmpty
              ? error.attempts
              : [SongStreamAttempt(error.provider, error.reason)],
        );
      }
      if (flight.answer.isCompleted) break;
    }
    if (identical(_flights[key], flight)) _flights.remove(key);
    if (flight.answer.isCompleted) return;
    if (stream != null) {
      if (failed.isNotEmpty) {
        stream = stream.after([...failed, ...stream.attempts]);
      }
      _refused.remove(key);
      _rest(stream.attempts, except: stream.provider);
      if (keep) _keep(key, stream);
      flight.answer.complete(stream);
      return;
    }
    var error = failure!;
    final offline =
        error.failure == SongStreamFailure.other && await _isOffline();
    error = SongStreamException(
      offline ? SongStreamFailure.offline : error.failure,
      message: error.message,
      provider: error.provider,
      attempts: failed,
    );
    if (error.failure != SongStreamFailure.offline) {
      _rest(error.attempts);
      if (error.failure.isOfSource) _cool(error.provider);
    }
    _log.w(
      'No stream (${error.failure.name}) from '
      '${error.provider.isEmpty ? 'any source' : error.provider}: '
      '${error.message}',
    );
    if (!flight.answer.isCompleted) flight.answer.completeError(error);
  }

  _Turn _askAccount(
    SongAccount account,
    _Flight flight,
    SongStreamRoute route,
  ) => (
    open: () => account.open(
      flight.media,
      quality: route.quality,
      requestId: flight.requestId,
    ),
    cancel: account.cancel,
  );

  _Turn _askExtensions(SongStreamRequest request, _Flight flight) => (
    open: () async {
      final reply = await _ask({
        ...request.fields,
        if (flight.force) 'stream_force_refresh': true,
      }, flight.requestId);
      if (reply['success'] != true) throw SongStreamException.fromReply(reply);
      return SongStream.fromReply(reply, now: _now());
    },
    cancel: _cancel,
  );

  static Future<SongStream> _open(Future<SongStream> Function() ask) async {
    try {
      return await ask();
    } on SongStreamException {
      rethrow;
    } on MissingPluginException {
      // The backend needs the app open; only playback runs without it.
      throw const SongStreamException(
        SongStreamFailure.other,
        message: 'Open the app to stream this song.',
      );
    } on PlatformException catch (error) {
      final message = error.message ?? '';
      throw SongStreamException(
        SongStreamFailure.of(error.code, message),
        message: message,
      );
    } catch (error) {
      throw SongStreamException(
        SongStreamFailure.of('', '$error'),
        message: '$error',
      );
    }
  }

  void _rest(List<SongStreamAttempt> attempts, {String? except}) {
    for (final attempt in attempts) {
      if (attempt.provider != except && attempt.failure.isOfSource) {
        _cool(attempt.provider);
      }
    }
  }

  void _cool(String provider) {
    if (provider.isNotEmpty) _cooling[provider] = _now().add(cooldown);
  }

  /// [stream] did not play: it is not answered again, its source is passed
  /// over for a while, and the song is looked up afresh next time.
  void reject(SongStream stream) {
    for (final key in _answers.keys.toList()) {
      if (!identical(_answers[key]!.stream, stream)) continue;
      _answers.remove(key);
      _refused.add(key);
    }
    _cool(stream.provider);
  }

  /// Nobody waits for the lookups of the owners [test] picks any more. One
  /// that no other owner waits for either is cancelled.
  void release(bool Function(Object owner, PlayableMedia media) test) {
    const error = SongStreamException(SongStreamFailure.cancelled);
    for (final lookup in _lookups.toList()) {
      if (lookup.released || !test(lookup.owner, lookup.media)) continue;
      lookup.released = true;
      final flight = lookup.flight;
      if (flight == null || flight.answer.isCompleted) continue;
      flight.lookups.remove(lookup);
      if (flight.lookups.isNotEmpty) continue;
      _flights.removeWhere((_, other) => identical(other, flight));
      flight.answer.completeError(error);
      unawaited(
        flight.cancel(flight.requestId).catchError((Object error) {
          _log.w('Could not cancel a stream lookup: $error');
        }),
      );
    }
  }

  static const _ahead = Object();
  final _aheadOf = <String, Future<SongStream?>>{};

  /// Where the song [media], one named to [prepare], streams from, once that
  /// is found; null when it was not.
  Future<SongStream?> found(PlayableMedia media) =>
      _aheadOf[media.source] ?? Future.value();

  /// Looks up [songs], the next ones to play, so they start at once. Songs
  /// asked for ahead before and not named now are given up. A song that is
  /// not found then is asked for again when it plays; while every source it
  /// has rests, it is only asked for then.
  void prepare(List<PlayableMedia> songs) {
    final wanted = {for (final song in songs) song.source};
    release(
      (owner, media) =>
          identical(owner, _ahead) && !wanted.contains(media.source),
    );
    final asked = {
      for (final lookup in _lookups)
        if (identical(lookup.owner, _ahead) && !lookup.released)
          lookup.media.source,
    };
    _aheadOf.removeWhere((source, _) => !asked.contains(source));
    for (final song in songs) {
      if (asked.add(song.source)) _aheadOf[song.source] = _prepare(song);
    }
  }

  Future<SongStream?> _prepare(PlayableMedia song) async {
    final lookup = _Lookup(song, _ahead);
    _lookups.add(lookup);
    try {
      final (route, key) = await _request(song);
      if (lookup.released) return null;
      final kept = _refused.contains(key) ? null : _kept(key);
      if (kept != null) return kept;
      if (_resting().contains(route.providers.first)) return null;
      return await _join(
        key,
        lookup,
        force: _refused.contains(key),
        route: route,
      );
    } on SongStreamException {
      // Playing the song asks again, and reports it.
    } catch (error) {
      _log.w('Could not look up the next song: $error');
    } finally {
      _lookups.remove(lookup);
    }
    return null;
  }

  static Future<Map<String, dynamic>> _askBackend(
    Map<String, dynamic> request,
    String requestId,
  ) => PlatformBridge.resolveStreamByStrategy(request, requestId: requestId);

  static Future<bool> _deviceOffline() async {
    try {
      final results = await ConnectivityMonitor.instance.check();
      return results.isNotEmpty &&
          results.every((result) => result == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }
}

typedef _Build = SongStreamRoute? Function(Set<String> resting);

/// One source asked for a song, and how to give that up.
typedef _Turn = ({
  Future<SongStream> Function() open,
  Future<void> Function(String requestId) cancel,
});

/// Someone waiting for the address of [media].
class _Lookup {
  _Lookup(this.media, this.owner);

  final PlayableMedia media;
  final Object owner;
  _Flight? flight;
  bool released = false;

  void check() {
    if (released) throw const SongStreamException(SongStreamFailure.cancelled);
  }
}

/// One question on its way to the sources.
class _Flight {
  _Flight(this.media, this.requestId, {required this.force}) {
    // Everyone waiting can have given up before the answer comes.
    answer.future.ignore();
  }

  final PlayableMedia media;
  final String requestId;
  final bool force;

  /// Gives up on the source asked now.
  Future<void> Function(String requestId) cancel = (_) async {};
  final lookups = <_Lookup>{};
  final answer = Completer<SongStream>();
}
