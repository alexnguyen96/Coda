import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/wanted_song.dart';

/// The web player of a service that an extension knows how to operate.
@immutable
class WebPlayer {
  const WebPlayer({
    required this.id,
    required this.service,
    required this.name,
    required this.about,
    required this.asks,
    required this.site,
    required this.find,
  });

  /// The id of the extension.
  final String id;

  /// What the service is called.
  final String service;

  /// What the phone is called among the speakers, and what it plays with.
  final String name;
  final String about;

  /// Said above the sign-in.
  final String asks;

  final Future<WebPlayerSite> Function() site;

  /// The id of a song at the service, null for one it does not have.
  final Future<String?> Function(WantedSong song) find;
}

/// Where a service has its web player, and what operates it.
@immutable
class WebPlayerSite {
  const WebPlayerSite({
    required this.address,
    required this.rules,
    this.signIn,
  });

  /// Reads what the extension [account] answers. Its player has to be at one
  /// of the [hosts] it may talk to.
  factory WebPlayerSite.of(
    Object? answer, {
    required String account,
    required List<String> hosts,
  }) {
    if (answer case {
      'address': final String address,
      'script': final String script,
    }) {
      final player = _website(address), signIn = answer['sign_in'];
      if (player == null || !hosts.any((host) => _covers(host, player.host))) {
        throw FormatException('No address the extension may use', address);
      }
      return WebPlayerSite(
        address: player,
        signIn: signIn is String ? _website(signIn) : null,
        rules: PageRules(
          account: account,
          script: '$hushScript$script',
          sites: [player.origin],
          blocked: [
            ...advertHosts,
            if (answer['blocked'] case final List<Object?> blocked)
              for (final rule in blocked)
                if (rule is String && _rule.hasMatch(rule)) rule,
          ],
        ),
      );
    }
    throw const FormatException('The extension describes no web player');
  }

  static final _rule = RegExp(r'^[a-z0-9.-]+\.[a-z]+(/[A-Za-z0-9._/-]*)?$');

  static Uri? _website(String address) {
    final uri = Uri.tryParse(address);
    return uri != null && uri.isScheme('https') && uri.host.isNotEmpty
        ? uri
        : null;
  }

  static bool _covers(String pattern, String host) => pattern.startsWith('*.')
      ? host.endsWith(pattern.substring(1))
      : host == pattern;

  final Uri address;
  final PageRules rules;

  /// Where the service takes a sign-in; null when it has none.
  final Uri? signIn;
}

/// What the script in the page says about the player, see
/// `docs/extension_web_player.md`.
@immutable
class WebPlayerState {
  const WebPlayerState({
    this.ready = false,
    this.signedIn = false,
    this.id = '',
    this.started = false,
    this.ended = false,
    this.playing = false,
    this.waiting = false,
    this.advert = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.problem = '',
  });

  /// Reads an [answer] of the page; null when the script is not in it.
  static WebPlayerState? of(String? answer) {
    if (answer == null || answer.isEmpty) return null;
    final Object? told;
    try {
      told = jsonDecode(answer);
    } on FormatException {
      return null;
    }
    if (told is! Map<String, Object?>) return null;
    final said = told;
    bool isSo(String name) => said[name] == true;
    Duration time(String name) => switch (said[name]) {
      final num ms when ms.isFinite && ms > 0 => Duration(
        milliseconds: ms.round(),
      ),
      _ => Duration.zero,
    };
    return WebPlayerState(
      ready: isSo('ready'),
      signedIn: isSo('signed_in'),
      id: '${said['id'] ?? ''}',
      started: isSo('started'),
      ended: isSo('ended'),
      playing: isSo('playing'),
      waiting: isSo('waiting'),
      advert: isSo('advert'),
      position: time('position_ms'),
      duration: time('duration_ms'),
      problem: '${said['problem'] ?? ''}',
    );
  }

  /// The page is loaded and takes songs.
  final bool ready;
  final bool signedIn;

  /// The song it was asked for last, or the next one it went on to.
  final String id;
  final bool started;
  final bool ended;
  final bool playing;

  /// It plays, and has no sound yet.
  final bool waiting;
  final bool advert;
  final Duration position;
  final Duration duration;

  /// Why the song does not start: [wantsSignIn], or something else.
  final String problem;

  static const wantsSignIn = 'sign_in';
}
