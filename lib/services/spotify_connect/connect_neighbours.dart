import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/services/link/client/link_client_bonsoir.dart';
import 'package:mornye/services/link/client/link_client_discovery.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/spotify_connect/sonos_start.dart';
import 'package:mornye/services/spotify_connect/speaker_blob.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyConnect');

/// The speaker belongs to a group, which has to be chosen in its place.
class SpeakerGrouped implements Exception {
  const SpeakerGrouped();
}

class SpeakerRefused implements Exception {
  const SpeakerRefused(this.why);
  final String why;
  @override
  String toString() => 'The speaker did not take the sign-in: $why';
}

/// A device of this network that plays Spotify, whoever is signed in on it.
@immutable
class NeighbourSpeaker {
  const NeighbourSpeaker({
    required this.id,
    required this.name,
    required this.address,
    this.app = '',
    this.takes = '',
    this.key = '',
    this.version = '',
    this.brand = '',
    this.model = '',
    this.starting = false,
  });

  /// What the device at [address] says of itself; null when it is none that
  /// can be signed in.
  static NeighbourSpeaker? fromAnswer(Uri address, String body) {
    final Map<dynamic, dynamic> json;
    try {
      final answer = jsonDecode(body);
      if (answer is! Map) return null;
      json = answer;
    } on FormatException {
      return null;
    }
    String text(String name) => switch (json[name]) {
      final String text => text.trim(),
      _ => '',
    };
    final id = text('deviceID'), name = text('remoteName');
    final status = json['status'];
    if (id.isEmpty || name.isEmpty || status is num && status != 101) {
      return null;
    }
    final key = text('publicKey');
    return NeighbourSpeaker(
      id: id,
      name: name,
      address: address,
      app: text('clientID'),
      takes: text('tokenType').toLowerCase(),
      key: key,
      version: text('version'),
      brand: text('brandDisplayName'),
      model: text('modelDisplayName'),
      starting:
          text('availability') == 'NOT-LOADED' ||
          // Says "INVALID".
          key == 'SU5WQUxJRA==',
    );
  }

  final String id;
  final String name;

  /// Where it takes a sign-in.
  final Uri address;

  /// The app at Spotify it plays with.
  final String app;

  /// The kind of sign-in it takes.
  final String takes;
  final String key;
  final String version;
  final String brand;
  final String model;

  /// Its Spotify part has not loaded yet.
  final bool starting;

  bool get isSonos => brand.toLowerCase() == 'sonos';
}

/// Finds the speakers of this network that play Spotify and signs them in to
/// the account, as Spotify's own app does. One that is signed in already is
/// among the account's devices.
class ConnectNeighbours {
  ConnectNeighbours({
    LinkServiceBrowser Function(String type)? browser,
    http.Client? client,
    SpeakerBlobMaker? blob,
    Future<void> Function(Duration time)? wait,
    SonosStart? sonos,
  }) : _create =
           browser ?? ((type) => BonsoirLinkServiceBrowser(serviceType: type)),
       _client = client ?? http.Client(),
       _blob = blob ?? nativeSpeakerBlob,
       _wait = wait ?? Future<void>.delayed,
       _sonos = sonos ?? SonosStart();

  static const serviceType = '_spotify-connect._tcp';

  /// The version of this way to sign in that this app speaks.
  static const _version = '2.7.1';
  static const _timeout = Duration(seconds: 10);
  static const _sonosApp = '9b377073ea334637b1406f329ce005de';

  /// What this app is called on the speaker.
  static const _me = 'Coda';

  final LinkServiceBrowser Function(String type) _create;
  final http.Client _client;
  final SpeakerBlobMaker _blob;
  final Future<void> Function(Duration time) _wait;
  final SonosStart _sonos;

  /// Those found, by the name of their service.
  final _found = <String, NeighbourSpeaker>{};
  LinkServiceBrowser? _browser;
  int _generation = 0;

  List<NeighbourSpeaker> get speakers =>
      {for (final speaker in _found.values) speaker.id: speaker}.values.toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  NeighbourSpeaker? find(String id) {
    for (final speaker in _found.values) {
      if (speaker.id == id) return speaker;
    }
    return null;
  }

  /// Looks for speakers until [stop], and tells [changed] about each.
  void start(void Function() changed) {
    stop();
    _found.clear();
    unawaited(_browse(_generation, changed));
  }

  Future<void> _browse(int generation, void Function() changed) async {
    final browser = _create(serviceType);
    try {
      final events = await browser.start();
      if (generation != _generation) return await browser.stop();
      _browser = browser;
      await for (final event in events) {
        if (generation != _generation) break;
        switch (event) {
          case LinkServiceResolved():
            unawaited(
              _meet(event).then((speaker) {
                if (speaker == null || generation != _generation) return;
                _found[event.name] = speaker;
                changed();
              }),
            );
          case LinkServiceLost():
            if (_found.remove(event.name) != null) changed();
        }
      }
    } on Object catch (error) {
      if (generation == _generation) {
        _log.w('Could not look for speakers nearby: $error');
      }
    }
  }

  void stop() {
    _generation++;
    final browser = _browser;
    _browser = null;
    if (browser != null) {
      unawaited(browser.stop().catchError((Object _) {}));
    }
  }

  static final _path = RegExp(r'^/[A-Za-z0-9/._-]*$');

  /// Asks the device behind [service] what it is.
  Future<NeighbourSpeaker?> _meet(LinkServiceResolved service) async {
    final host = service.addresses
        .where(isNearby)
        .fold<String?>(
          null,
          (best, address) =>
              best == null || best.contains(':') && !address.contains(':')
              ? address
              : best,
        );
    var path = service.attributes.entries
        .firstWhere(
          (entry) => entry.key.toLowerCase() == 'cpath',
          orElse: () => const MapEntry('', '/'),
        )
        .value
        .trim();
    if (!path.startsWith('/')) path = '/$path';
    if (host == null || !_path.hasMatch(path)) return null;
    final address = Uri(
      scheme: 'http',
      host: host,
      port: service.port,
      path: path,
    );
    try {
      return await _ask(address);
    } on Object catch (error) {
      _log.w('A speaker nearby did not answer: ${error.runtimeType}');
      return null;
    }
  }

  Future<NeighbourSpeaker?> _ask(Uri address) async {
    final response = await _client
        .get(
          address.replace(
            queryParameters: {'action': 'getInfo', 'version': _version},
          ),
        )
        .timeout(_timeout);
    return response.statusCode == 200
        ? NeighbourSpeaker.fromAnswer(address, _textOf(response))
        : null;
  }

  /// A sign-in never goes further than this network.
  static bool isNearby(String address) {
    final ip = InternetAddress.tryParse(address);
    if (ip == null || ip.isLoopback) return false;
    final raw = ip.rawAddress;
    return ip.type == InternetAddressType.IPv4
        ? raw[0] == 10 ||
              raw[0] == 172 && raw[1] >= 16 && raw[1] < 32 ||
              raw[0] == 192 && raw[1] == 168 ||
              raw[0] == 169 && raw[1] == 254
        : raw[0] & 0xfe == 0xfc;
  }

  // Signing in

  /// Signs [speaker] in as the account of [client]. Throws [SpeakerRefused],
  /// [SpeakerGrouped] or a [ServiceException].
  Future<void> signIn(
    NeighbourSpeaker speaker,
    SpotifyLibraryClient client,
  ) async {
    _log.i(
      'Signing in a speaker nearby: ${speaker.brand} ${speaker.model}, '
      'takes ${speaker.takes}',
    );
    switch (speaker.takes) {
      case 'authorization_code':
        await _signInWithCode(await _loaded(speaker), client);
      case 'accesstoken':
        if (speaker.app.isEmpty) throw const SpeakerRefused('no app');
        final token = await client.connectTokenFor(
          client: speaker.app,
          device: speaker.id,
        );
        _check(
          await _addUser(speaker, {
            'userName': client.connectUser,
            'blob': token,
            'clientKey': speaker.app,
            'tokenType': 'accesstoken',
            'loginId': client.connectUser,
          }),
        );
      default:
        final pass = await client.playerPass();
        final made = await _blob(
          access: pass.access,
          device: pass.device,
          user: client.connectUser,
          speaker: speaker.id,
          speakerKey: speaker.key,
        );
        _check(
          await _addUser(speaker, {
            'userName': client.connectUser,
            'blob': made.blob,
            'clientKey': made.key,
            'tokenType': 'default',
            'loginId': client.connectUser,
          }),
        );
    }
  }

  void _check(({int status, int said}) answer) {
    // Some say only that they had this account already.
    if (answer.said == 101 || answer.status == 404 && answer.said == 0) return;
    throw SpeakerRefused('${answer.status}/${answer.said}');
  }

  Future<({int status, int said})> _addUser(
    NeighbourSpeaker speaker,
    Map<String, String> fields,
  ) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            speaker.address.replace(queryParameters: {'action': 'addUser'}),
            body: {
              'action': 'addUser',
              'version': speaker.version.isEmpty ? _version : speaker.version,
              'deviceName': _me,
              'deviceId': '${sha1.convert(utf8.encode(_me))}',
              ...fields,
            },
          )
          .timeout(_timeout);
    } on Object catch (error) {
      if (error is! IOException &&
          error is! TimeoutException &&
          error is! http.ClientException) {
        rethrow;
      }
      throw const ServiceException(ServiceProblem.offline);
    }
    var said = 0;
    try {
      if (jsonDecode(_textOf(response)) case {'status': final num status}) {
        said = status.toInt();
      }
    } on FormatException {
      // Some answer with half a word. The list of devices tells then.
      if (response.statusCode == 200) said = 101;
    }
    return (status: response.statusCode, said: said);
  }

  static String _textOf(http.Response response) =>
      utf8.decode(response.bodyBytes, allowMalformed: true);

  /// [speaker] once its Spotify part has loaded, which a sign-in without
  /// anything in it starts.
  Future<NeighbourSpeaker> _loaded(NeighbourSpeaker speaker) async {
    if (!speaker.starting) return speaker;
    await _addUser(speaker, {
      'tokenType': speaker.takes,
      'clientKey': '',
      'blob': '',
    });
    for (var tries = 0; tries < 8; tries++) {
      await _wait(const Duration(seconds: 1));
      try {
        final now = await _ask(speaker.address);
        if (now != null && !now.starting) return now;
      } on Object {
        // It is busy starting.
      }
    }
    return speaker;
  }

  /// For one that trades a code for a sign-in of its own. It often turns the
  /// first tries down while it gets ready.
  Future<void> _signInWithCode(
    NeighbourSpeaker speaker,
    SpotifyLibraryClient client,
  ) async {
    final app = speaker.isSonos || speaker.app.isEmpty
        ? _sonosApp
        : speaker.app;
    var now = speaker;
    var code = await client.connectCodeFor(app);
    for (var tries = 1; ; tries++) {
      final answer = await _addUser(now, {
        'userName': client.connectUser,
        'loginId': client.connectUser,
        'tokenType': 'authorization_code',
        'clientKey': '',
        'blob': code,
      });
      if (answer.said == 101) return;
      if (answer.status == 500) throw const SpeakerGrouped();
      final early = answer.said == 203;
      if (!early && answer.said != 202 || tries >= 6) {
        throw SpeakerRefused('${answer.status}/${answer.said}');
      }
      await _wait(const Duration(milliseconds: 250));
      if (early) now = await _loaded(now.asStarting());
      // A code can be good for one try only.
      if (early || tries >= 2) code = await client.connectCodeFor(app);
    }
  }

  // Afterwards

  /// A Sonos can take the song and stay silent. Presses its own play when
  /// the speaker [id], or the one called [name], is one that does.
  Future<void> nudge(String id, String name) async {
    for (final speaker in _found.values) {
      if (speaker.isSonos && (speaker.id == id || speaker.name == name)) {
        return _sonos.ifSilent(speaker.address.host);
      }
    }
  }
}

extension on NeighbourSpeaker {
  NeighbourSpeaker asStarting() => NeighbourSpeaker(
    id: id,
    name: name,
    address: address,
    app: app,
    takes: takes,
    key: key,
    version: version,
    brand: brand,
    model: model,
    starting: true,
  );
}
