import 'dart:async';

import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyLyrics');

/// Lets the native lyrics search ask Spotify as the linked account, which has
/// the lyrics of its own apps. A sign-in lasts an hour, so it is handed over
/// before each search.
class SpotifyLyricsAccount {
  SpotifyLyricsAccount({
    required this.wanted,
    required this.talk,
    Future<void> Function(Map<String, dynamic> request) run = _runNative,
  }) : _run = run;

  /// The id of the source among the lyrics sources.
  static const sourceId = 'spotify_account';

  /// The longest a search waits for the sign-in; the other sources need none.
  static const _patience = Duration(seconds: 5);

  /// Whether the person turned the source on and linked an account.
  final bool Function() wanted;

  final Future<T> Function<T>(
    Future<T> Function(SpotifyLibraryClient client) use,
  )
  talk;
  final Future<void> Function(Map<String, dynamic> request) _run;

  ({String access, String badge})? _given;
  Future<void>? _giving;

  /// Hands over a sign-in that is good for a search that starts now.
  Future<void> ready() => (_giving ??= _give().whenComplete(
    () => _giving = null,
  )).timeout(_patience, onTimeout: () {});

  Future<void> _give() async {
    try {
      final pass = wanted() ? await _pass() : null;
      if (pass == _given) return;
      await _run({
        'operation': 'account_songs_lyrics',
        'service': 'spotify',
        'access': pass?.access ?? '',
        'badge': pass?.badge ?? '',
      });
      _given = pass;
    } on ServiceException catch (error) {
      _log.d('No lyrics from Spotify now: ${error.problem.name}');
    } on Object catch (error) {
      _log.w('Could not hand over the sign-in: ${error.runtimeType}');
    }
  }

  /// The sign-in that is good now; null once nobody is linked.
  Future<({String access, String badge})?> _pass() async {
    try {
      return await talk((client) => client.requestPass());
    } on ServiceException catch (error) {
      if (error.problem == ServiceProblem.signedOut) return null;
      rethrow;
    }
  }

  static Future<void> _runNative(Map<String, dynamic> request) =>
      PlatformBridge.runNativeDataJob(request);
}
