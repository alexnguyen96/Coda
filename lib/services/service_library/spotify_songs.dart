import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/streaming/song_account.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifySongs');

/// Why no song plays with the account, whichever it is.
enum SpotifySongsProblem {
  /// The sign-in does not allow it, or has run out.
  signIn,

  /// The account pays nothing.
  premium,
}

/// Plays songs with the person's Spotify account, as Spotify's own apps do.
/// It takes Premium. The songs only play: nothing of them is kept.
class SpotifySongs implements SongAccount {
  SpotifySongs({
    required this.talk,
    required this.samples,
    Future<Map<String, dynamic>> Function(
          Map<String, dynamic> request,
          String? requestId,
        )
        run =
        _runNative,
    Future<void> Function(String requestId) cancel =
        PlatformBridge.cancelNativeDataJob,
  }) : _run = run,
       _cancel = cancel;

  /// Lets a conversation with Spotify run as the account. Throws
  /// [ServiceException] when nobody is signed in.
  final Future<T> Function<T>(
    Future<T> Function(SpotifyLibraryClient client) use,
  )
  talk;

  /// Whether the player needs samples, for want of Ogg Vorbis.
  final bool samples;

  final Future<Map<String, dynamic>> Function(
    Map<String, dynamic> request,
    String? requestId,
  )
  _run;
  final Future<void> Function(String requestId) _cancel;

  static const accountId = 'account:spotify';

  /// How much longer or shorter a song found by its name may be.
  static const _closeEnough = Duration(seconds: 5);
  static const _keptAnswers = 300;

  @override
  String get id => accountId;
  @override
  String get name => 'Spotify Premium';

  /// Why nothing plays, until a song does or the account changes.
  ValueListenable<SpotifySongsProblem?> get problem => _problem;
  final _problem = ValueNotifier<SpotifySongsProblem?>(null);

  /// What Spotify calls the songs asked for, by their source.
  final _found = <String, String>{};
  final _asking = <String>{};

  @override
  Future<SongStream> open(
    PlayableMedia media, {
    required String quality,
    required String requestId,
  }) async {
    _asking.add(requestId);
    try {
      return await talk((client) => _open(client, media, quality, requestId));
    } on ServiceException catch (error) {
      if (error.problem == ServiceProblem.signedOut) {
        _problem.value = SpotifySongsProblem.signIn;
      }
      throw _failure(switch (error.problem) {
        ServiceProblem.signedOut => SongStreamFailure.signIn,
        ServiceProblem.offline => SongStreamFailure.offline,
        ServiceProblem.busy => SongStreamFailure.rateLimited,
        _ => SongStreamFailure.other,
      }, 'Spotify: ${error.problem.name}');
    } finally {
      _asking.remove(requestId);
    }
  }

  @override
  Future<void> cancel(String requestId) async {
    if (_asking.remove(requestId)) await _cancel(requestId);
  }

  void _check(String requestId) {
    if (!_asking.contains(requestId)) {
      throw _failure(SongStreamFailure.cancelled);
    }
  }

  Future<SongStream> _open(
    SpotifyLibraryClient client,
    PlayableMedia media,
    String quality,
    String requestId,
  ) async {
    final uri = _found[media.source] ??= await _find(client, media);
    while (_found.length > _keptAnswers) {
      _found.remove(_found.keys.first);
    }
    _check(requestId);
    var pass = await client.playerPass();
    var renewed = false;
    for (final recording in (await client.recordings(uri)).take(3)) {
      final rate = _rateFor(quality, recording.files);
      final file = recording.files[rate]!;
      final addresses = await client.addressesOf(file);
      if (addresses.isEmpty) continue;
      for (;;) {
        _check(requestId);
        final answer = await _ask({
          'operation': 'account_songs_open',
          'access': pass.access,
          'device': pass.device,
          'track': recording.id,
          'file': file,
          'addresses': addresses,
          'samples': samples,
        }, requestId);
        if (answer['status'] == 'sign_in' && !renewed) {
          renewed = true;
          pass = await client.playerPass(refused: pass.access);
          continue;
        }
        if (answer['status'] == 'refused') break;
        return _stream(answer, uri, recording, rate, quality);
      }
    }
    throw _failure(SongStreamFailure.notFound, 'Not available at Spotify');
  }

  SongStream _stream(
    Map<String, dynamic> answer,
    String uri,
    SpotifyRecording recording,
    int rate,
    String quality,
  ) {
    final status = answer['status'], message = '${answer['message'] ?? ''}';
    final url = Uri.tryParse('${answer['url'] ?? ''}');
    if (status == 'open' && url != null && url.isScheme('http')) {
      _problem.value = null;
      return SongStream(
        url: url,
        container: '${answer['container']}',
        codec: 'vorbis',
        bitrate: rate * 1000,
        sampleRate: 44100,
        duration: recording.duration,
        provider: id,
        providerName: name,
        trackId: uri,
        quality: quality,
        qualityLabel: '$rate kbps',
        playsOnly: true,
      );
    }
    _log.w('Spotify did not play a song: $status');
    switch (status) {
      case 'sign_in':
        _problem.value = SpotifySongsProblem.signIn;
        throw _failure(SongStreamFailure.signIn, message);
      case 'premium':
        _problem.value = SpotifySongsProblem.premium;
        throw _failure(SongStreamFailure.other, message);
      case 'rate_limited':
        throw _failure(SongStreamFailure.rateLimited, message);
      default:
        throw _failure(SongStreamFailure.other, message);
    }
  }

  SongStreamException _failure(
    SongStreamFailure failure, [
    String message = '',
  ]) => SongStreamException(failure, message: message, provider: id);

  /// The rate to play in one of the qualities extensions are asked for, or
  /// the nearest there is.
  static int _rateFor(String quality, Map<int, String> files) =>
      switch (quality) {
        'low' => const [96, 160, 320],
        'high' => const [160, 96, 320],
        _ => const [320, 160, 96],
      }.firstWhere(files.containsKey);

  static final _uri = RegExp(r'^spotify:(?:track:)?([0-9A-Za-z]{22})$');
  static final _page = RegExp(
    r'^https://open\.spotify\.com/(?:intl-[a-z]+/)?track/([0-9A-Za-z]{22})',
  );

  /// What Spotify calls [track] when that came from there.
  static String? uriOf(Track track) {
    final match =
        _uri.firstMatch(track.id) ?? _page.firstMatch(track.externalUrl ?? '');
    return match == null ? null : 'spotify:track:${match.group(1)}';
  }

  Future<String> _find(SpotifyLibraryClient client, PlayableMedia media) async {
    final track = streamedTrack(media);
    if (track == null) throw _failure(SongStreamFailure.notFound);
    if (uriOf(track) case final uri?) return uri;
    final uri = (await client.find([track])).single;
    final wanted = media.duration ?? Duration(seconds: track.duration);
    final length = uri == null ? null : client.lengthOf(uri);
    if (uri == null ||
        wanted > Duration.zero &&
            length != null &&
            (length - wanted).abs() > _closeEnough) {
      throw _failure(SongStreamFailure.notFound, 'Not found at Spotify');
    }
    return uri;
  }

  Future<Map<String, dynamic>> _ask(
    Map<String, dynamic> request,
    String? requestId,
  ) async {
    try {
      return await _run({...request, 'service': 'spotify'}, requestId);
    } on PlatformException catch (error) {
      final message = error.message ?? '';
      throw _failure(SongStreamFailure.of(error.code, message), message);
    }
  }

  /// Forgets the account, once it is signed out or another one is.
  Future<void> signOut() async {
    _problem.value = null;
    try {
      await _ask({'operation': 'account_songs_sign_out'}, null);
    } on Object catch (error) {
      _log.w('Could not end playing with Spotify: ${error.runtimeType}');
    }
  }

  static Future<Map<String, dynamic>> _runNative(
    Map<String, dynamic> request,
    String? requestId,
  ) => PlatformBridge.runNativeDataJob(request, requestId: requestId);
}
