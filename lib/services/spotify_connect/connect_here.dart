import 'dart:async';

import 'package:flutter/services.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/player_visit.dart';
import 'package:mornye/services/spotify_connect/spotify_page_rules.dart';

/// Makes this phone one of the devices that play Spotify: Spotify's own web
/// player, which the app keeps out of sight.
class ConnectHere {
  ConnectHere({
    required this.name,
    required this.about,
    this.asks = '',
    PlayerPage? page,
  }) : _page = page ?? PlayerPage.instance;

  /// What the phone is called among the devices, and what it plays with.
  final String name;
  final String about;

  /// Said above its sign-in.
  final String asks;

  final PlayerPage _page;

  static final player = Uri.https('open.spotify.com', '/');
  static final signIn = Uri.https('accounts.spotify.com', '/login', {
    'continue': '$player',
  });

  /// The cookie a sign-in at Spotify's website leaves.
  static const pass = 'sp_dc';

  /// What the web player calls itself among the devices.
  static const _called = 'web player';

  bool get offered => _page.offered;

  static bool isPlayer(String name) => name.toLowerCase().startsWith(_called);

  /// The headphones were unplugged; the player is silent until [hush].
  Stream<void> get unplugged =>
      _page.news.where((news) => news.event == PageEvent.unplugged);

  /// The player stopped and is no device any more.
  Stream<void> get gone =>
      _page.news.where((news) => news.event == PageEvent.gone);

  /// The page could not be loaded.
  Stream<void> get failed =>
      _page.news.where((news) => news.event == PageEvent.failed);

  Future<bool> get signedIn =>
      _page.hasCookie(spotifyPageRules.account, player, pass);

  /// Shows the player for a sign-in of its own.
  PlayerVisit get visit => PlayerVisit(
    address: signIn,
    rules: spotifyPageRules,
    about: asks,
    done: () => signedIn,
  );

  /// The device the player has signed on as, as far as the page shows it.
  Future<String?> get device async {
    try {
      return RegExp(
        r'/connect-state/v1/devices/hobs_([0-9A-Za-z]{16,})',
      ).firstMatch(await _page.run(_calls) ?? '')?.group(1);
    } on PlatformException {
      return null;
    }
  }

  /// The addresses the player has asked for its devices.
  static const _calls =
      "performance.getEntriesByType('resource').map((e) => e.name)"
      ".filter((e) => e.includes('/connect-state/v1/devices/')).join(' ')";

  Future<void> open() => _page.open(player, rules: spotifyPageRules);
  Future<void> hush(bool on) => _page.mute(on);

  Future<void> close() async {
    if (!offered) return;
    try {
      await _page.close();
    } on PlatformException {
      // There is no page then.
    }
  }

  /// Signs the player out, for when the account is unlinked here.
  Future<void> forget() async {
    if (!offered) return;
    try {
      await _page.forget(spotifyPageRules.account, [player, signIn]);
    } on PlatformException {
      // The phone has no web view.
    }
  }
}
