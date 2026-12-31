import 'package:flutter/foundation.dart';

/// What holds for the page of a service while it is open.
@immutable
class PageRules {
  const PageRules({
    required this.account,
    this.blocked = const [],
    this.script = '',
    this.sites = const [],
  });

  /// Whose sign-in the page has. Each service has its own.
  final String account;

  /// What the page may not load: a host with all below it, such as
  /// `example.com`, or a part of one, such as `example.com/ads/`.
  final List<String> blocked;

  /// Runs on the [sites] before their own scripts.
  final String script;

  /// Origins, such as `https://example.com`.
  final List<String> sites;
}

/// Lets a page be silenced from outside, by [hushCall]. The sounds of a
/// player are often in no document, so each is noted when it starts.
const hushScript = r'''
(() => {
  const sounds = new Set();
  let silent = false;
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    sounds.add(this);
    if (silent) this.muted = true;
    return play.apply(this, arguments);
  };
  window.codaHush = (on) => {
    silent = on;
    for (const sound of sounds) sound.muted = on;
    return 'done';
  };
})();
''';

String hushCall(bool on) => 'window.codaHush ? window.codaHush($on) : ""';

/// Hosts that serve advertisements or count who saw them, on any website.
const advertHosts = [
  'doubleclick.net',
  'googlesyndication.com',
  'googleadservices.com',
  'googletagservices.com',
  'googletagmanager.com',
  'google-analytics.com',
  'adservice.google.com',
  'imasdk.googleapis.com',
  'adnxs.com',
  'adsafeprotected.com',
  'adswizz.com',
  'amazon-adsystem.com',
  'casalemedia.com',
  'criteo.com',
  'doubleverify.com',
  'innovid.com',
  'moatads.com',
  'pubmatic.com',
  'rubiconproject.com',
  'scorecardresearch.com',
  'triplelift.com',
];
