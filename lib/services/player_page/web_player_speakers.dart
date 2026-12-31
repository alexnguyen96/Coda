import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/player_visit.dart';
import 'package:mornye/services/player_page/web_player.dart';
import 'package:mornye/services/song_speakers.dart';
import 'package:mornye/services/speaker_volume.dart';
import 'package:mornye/services/wanted_song.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('WebPlayer');

/// How far the song of the player has come in the page.
enum _Song {
  none,

  /// Known here, and the page has not been asked for it.
  held,

  /// Asked for, and not heard yet.
  asked,

  /// It plays, or was paused.
  on,

  /// Its end has been told.
  over,
}

/// Plays the queue on this phone with the web players of services, which run
/// unseen in the app. A page gets the ids of the song and of the next one,
/// so that it goes from one to the other by itself; this app follows along.
class WebPlayerSpeakers implements SongSpeakers {
  WebPlayerSpeakers({PlayerPage? page, DateTime Function() now = DateTime.now})
    : _page = page ?? PlayerPage.instance,
      _now = now {
    _page.news.listen(_onNews);
  }

  static final instance = WebPlayerSpeakers();

  /// Marks the devices of this kind among all receivers.
  static const kind = 'page';
  static const _prefix = '$kind:';

  /// Why a player was no good, in the message of the error.
  static const signIn = 'WEB_PLAYER_SIGN_IN';
  static const unreachable = 'WEB_PLAYER_UNREACHABLE';

  static const _loadsWithin = 25;
  static const _playsWithin = Duration(seconds: 25);
  static const _goneAfter = Duration(seconds: 20);
  static const _stuckAfter = Duration(seconds: 25);

  /// How long a page may still tell what was before a command.
  static const _settles = Duration(milliseconds: 1500);
  static const _known = 300;

  final PlayerPage _page;
  final DateTime Function() _now;
  final _events = StreamController<Map<Object?, Object?>>.broadcast(sync: true);

  List<WebPlayer> _players = const [];
  bool _looking = false;

  /// Those the listener plays with as a guest.
  final _guests = <String>{};
  final _ids = <String, String?>{};

  WebPlayer? _player;
  int _revision = 0;

  /// Where the page is.
  String _host = '';
  bool _failed = false;

  int _token = -1;
  _Song _phase = _Song.none;
  String _id = '';

  /// The song that comes next, and the one the page knows of.
  String _next = '', _told = '';
  Duration _start = Duration.zero;
  WebPlayerState? _said;
  DateTime _saidAt = DateTime(0);

  /// What was asked for last, which the page may not show at once.
  bool _plays = false;
  DateTime _playsUntil = DateTime(0);
  Timer? _answer;
  Timer? _tick;

  /// When the song came to a halt that nobody asked for.
  DateTime? _waitsSince;

  late final _volume = SpeakerVolume(send: (_) async {}, now: _now);

  @override
  String get speakerKind => kind;

  @override
  Stream<Map<Object?, Object?>> get events => _events.stream;

  @override
  bool get offered => _page.offered && _players.isNotEmpty;

  @override
  bool get connected => _player != null;

  /// Offers [players] from now on.
  void use(List<WebPlayer> players) {
    _players = players;
    if (_player case final player?) {
      _player = _find(player.id);
      if (_player == null) {
        _player = player;
        unawaited(_leave('its extension is gone'));
      }
    }
    _tellDevices();
  }

  WebPlayer? _find(String id) =>
      _players.where((player) => player.id == id).firstOrNull;

  @override
  Future<Object?> invoke(String method, Map<String, Object?> given) async {
    switch (method) {
      case 'discover':
        _looking = given['on'] == true;
        _tellDevices();
      case 'connect':
        await _connect('${given['deviceId']}'.substring(_prefix.length));
      case 'disconnect':
        await _leave('asked to');
      case 'load':
        await _load(given);
      case 'play':
        await _play();
      case 'pause' || 'stop':
        await _pause();
      case 'seek':
        await _seek(Duration(milliseconds: (given['position'] as num).toInt()));
      case 'position':
        return _position.inMilliseconds;
    }
    return null;
  }

  void _tellDevices() {
    if (!_looking) return;
    _events.add({
      'devices': [
        if (offered)
          for (final player in _players)
            {
              'id': '$_prefix${player.id}',
              'name': player.name,
              'model': player.about,
              'kind': kind,
            },
      ],
    });
  }

  Never _fail(String message, {Object? details}) => throw PlatformException(
    code: 'WEB_PLAYER',
    message: message,
    details: details,
  );

  // The page

  void _onNews(PageNews news) {
    switch (news.event) {
      case PageEvent.address:
        _host = Uri.tryParse(news.about)?.host ?? '';
      case PageEvent.failed:
        _failed = true;
      case PageEvent.gone:
        _failed = true;
        if (connected) unawaited(_leave('the page stopped'));
      case PageEvent.unplugged:
        if (connected) unawaited(_onUnplugged());
    }
  }

  /// Runs `codaPlayer.[method]` in the page. Answers with how the player is
  /// then, null when the page has none.
  Future<WebPlayerState?> _call(
    String method, [
    List<Object?> arguments = const [],
  ]) async {
    final given = arguments.map(jsonEncode).join(', ');
    try {
      return WebPlayerState.of(
        await _page.run(
          'window.codaPlayer '
          '? JSON.stringify(window.codaPlayer.$method($given)) : ""',
        ),
      );
    } on PlatformException catch (error) {
      _log.w('The page did not take "$method": ${error.message}');
      return null;
    }
  }

  Future<void> _connect(String id) async {
    final player = _find(id) ?? _fail(unreachable);
    if (_player != null) await _leave('another player was chosen');
    final WebPlayerSite site;
    try {
      site = await player.site();
    } on Object catch (error) {
      _log.w('${player.id} did not say where its player is: $error');
      _fail(unreachable);
    }
    final state = await _open(site);
    final signsIn = site.signIn;
    final asks =
        state != null &&
        !state.signedIn &&
        signsIn != null &&
        !_guests.contains(id);
    // The service has something to say on another page first.
    final elsewhere =
        state == null && !_failed && _host != '' && _host != site.address.host;
    if (state == null || asks) {
      await _close();
      if (!asks && !elsewhere) _fail(unreachable);
      _fail(
        signIn,
        details: PlayerVisit(
          address: asks ? signsIn : site.address,
          rules: site.rules,
          about: player.asks,
          done: () async {
            final state = await _call('state');
            return state != null && state.ready && (state.signedIn || !asks);
          },
          skip: asks ? () => _guests.add(id) : null,
        ),
      );
    }
    _forgetSong();
    _player = player;
    _volume.begin(null, hush: _page.mute);
    _revision++;
    _tell();
    _watch();
  }

  /// Loads the page and waits until it takes songs.
  Future<WebPlayerState?> _open(WebPlayerSite site) async {
    _failed = false;
    _host = '';
    try {
      await _page.open(site.address, rules: site.rules);
    } on PlatformException catch (error) {
      _log.w('The page could not be opened: ${error.message}');
      _failed = true;
    }
    for (var tries = _loadsWithin; tries > 0 && !_failed; tries--) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final state = await _call('state');
      if (state?.ready ?? false) return state;
    }
    return null;
  }

  Future<void> _close() async {
    try {
      await _page.close();
    } on PlatformException {
      // There is no page then.
    }
  }

  /// The page is silent already. It pauses, and may be heard again then.
  Future<void> _onUnplugged() async {
    try {
      await _pause();
      await _page.mute(_volume.silent);
    } on Object catch (error) {
      _log.w('The page did not pause: $error');
      await _leave('it could not be paused');
    }
  }

  Future<void> _leave(String why) async {
    if (_player == null) return;
    _forgetSong();
    _volume.end();
    _player = null;
    _events.add({'connected': false, 'reason': why});
    await _close();
  }

  // The song

  void _forgetSong() {
    _token = -1;
    _phase = _Song.none;
    _id = _next = _told = '';
    _said = _waitsSince = null;
    _answer?.cancel();
    _tick?.cancel();
  }

  Future<String?> _idOf(WebPlayer player, WantedSong song) async {
    final key =
        '${player.id}\n${song.title}\n${song.artist}\n${song.isrc}'
        '\n${song.source}';
    if (_ids.containsKey(key)) return _ids[key];
    final id = await player.find(song);
    if (_ids.length >= _known) _ids.remove(_ids.keys.first);
    return _ids[key] = id;
  }

  Future<void> _load(Map<String, Object?> given) async {
    final player = _player ?? _fail(unreachable);
    final token = _token = given['token']! as int;
    // Only a song that follows the last one can be there already: one the
    // person chose starts anew.
    final follows = _phase == _Song.over;
    _phase = _Song.held;
    _start = Duration.zero;
    _next = '';
    _answer?.cancel();
    final String? id;
    try {
      id = await _idOf(player, given['song']! as WantedSong);
    } on Object catch (error) {
      _log.w('${player.id} did not find the song: $error');
      _fail(unreachable);
    }
    if (token != _token) return;
    if (id == null) _fail(SongSpeakers.notFound);
    _id = id;
    final next = (given['next'] as List<WantedSong>? ?? const []).firstOrNull;
    if (next != null) unawaited(_findNext(player, next, token));
    final said = _said;
    if (follows && said != null && said.id == id && !said.ended) {
      _phase = _Song.on;
      _follow(said, at: _saidAt);
    }
  }

  Future<void> _findNext(WebPlayer player, WantedSong song, int token) async {
    try {
      final id = await _idOf(player, song);
      // A page cannot tell a song from its repetition.
      if (id == null || id == _id || token != _token) return;
      _next = id;
      await _tellNext();
    } on Object catch (error) {
      _log.w('The next song was not found: $error');
    }
  }

  Future<void> _tellNext() async {
    if (_phase != _Song.on || _next == _told) return;
    final next = _told = _next;
    await _call('next', [next]);
  }

  Future<void> _play() async {
    switch (_phase) {
      case _Song.none || _Song.asked:
        return;
      case _Song.on:
        if (_isPlaying) return;
        _expect(playing: true);
        _take(await _call('play') ?? _fail(unreachable));
      case _Song.held || _Song.over:
        await _ask();
    }
  }

  Future<void> _ask() async {
    final token = _token;
    _phase = _Song.asked;
    _told = _next;
    _expect(playing: true);
    WebPlayerState? state;
    // The page may still load the song before.
    for (var tries = 10; state == null && tries > 0; tries--) {
      if (tries < 10) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (token != _token || _phase != _Song.asked) return;
      state = await _call('open', [
        _id,
        {'position_ms': _start.inMilliseconds, 'next': _told},
      ]);
    }
    if (token != _token || _phase != _Song.asked) return;
    if (state == null) {
      _phase = _Song.held;
      _fail(unreachable);
    }
    _await(token);
    _take(state);
  }

  /// Gives up on a song that does not start.
  void _await(int token) {
    _answer?.cancel();
    _answer = Timer(_playsWithin, () {
      if (token == _token && _phase == _Song.asked) _refuse('it did not start');
    });
  }

  /// Tells that the song does not play, for a [reason] that holds for the
  /// next ones too or for one of its own.
  void _refuse(String why, {String? reason}) {
    final player = _player;
    if (player == null) return;
    _log.w('${player.id} does not play the song: $why');
    _answer?.cancel();
    _phase = _Song.held;
    unawaited(_call('pause'));
    // It is asked for when the player is chosen again.
    if (reason == signIn) _guests.remove(player.id);
    _tell({'token': _token, 'failed': true, 'reason': ?reason});
  }

  Future<void> _pause() async {
    if (_phase != _Song.asked && _phase != _Song.on) return;
    // A song that has not started begins anew.
    if (_phase == _Song.asked) _phase = _Song.held;
    _answer?.cancel();
    _expect(playing: false);
    final state = await _call('pause');
    if (state != null) {
      _take(state);
    } else if (_phase == _Song.on) {
      _fail(unreachable);
    }
  }

  Future<void> _seek(Duration position) async {
    if (_phase != _Song.on) {
      if (_phase == _Song.over) _phase = _Song.held;
      _start = position;
      return;
    }
    _take(await _call('seek', [position.inMilliseconds]) ?? _fail(unreachable));
  }

  void _expect({required bool playing}) {
    _plays = playing;
    _playsUntil = _now().add(_settles);
  }

  bool get _isPlaying {
    final said = _said;
    if (_now().isBefore(_playsUntil)) return _plays;
    return said != null && (said.playing || said.waiting);
  }

  Duration get _position {
    final said = _said;
    if (said == null || _phase != _Song.on && _phase != _Song.over) {
      return _start;
    }
    if (!said.playing || said.advert) return said.position;
    final now = said.position + _now().difference(_saidAt);
    return said.duration > Duration.zero && now > said.duration
        ? said.duration
        : now;
  }

  // What the page says

  void _take(WebPlayerState state) {
    _follow(state);
    _watch();
  }

  /// Looks at the page again before long.
  void _watch() {
    _tick?.cancel();
    if (_player == null) return;
    final said = _said;
    final wait = switch (_phase) {
      _Song.asked => const Duration(milliseconds: 400),
      _Song.on when _isPlaying =>
        said != null &&
                said.duration > Duration.zero &&
                said.duration - _position < const Duration(seconds: 3)
            ? const Duration(milliseconds: 250)
            : const Duration(seconds: 1),
      _Song.over when _isPlaying => const Duration(seconds: 1),
      _Song.held => const Duration(seconds: 2),
      _ => const Duration(seconds: 5),
    };
    _tick = Timer(wait, _look);
  }

  Future<void> _look() async {
    final player = _player, tick = _tick;
    final state = await _call('state');
    // Something was asked of it meanwhile, which has its own answer.
    if (!identical(player, _player) || !identical(tick, _tick)) return;
    if (state != null) return _take(state);
    // It loads a song, or has gone somewhere else.
    if (_phase == _Song.on && _now().difference(_saidAt) > _goneAfter) {
      await _leave('the player is not in the page any more');
    } else {
      _watch();
    }
  }

  void _follow(WebPlayerState state, {DateTime? at}) {
    if (_player == null) return;
    _said = state;
    _saidAt = at ?? _now();
    _volume.silence(state.advert);
    switch (_phase) {
      case _Song.held when state.playing && !_isPlaying:
        // It was still loading when it was told to pause.
        unawaited(_call('pause'));
      case _Song.none || _Song.held || _Song.over:
        break;
      case _Song.asked when state.id != _id || state.ended:
        break;
      case _Song.asked when state.advert:
        // The song comes after it, however long that takes.
        _await(_token);
      case _Song.asked when state.problem.isNotEmpty:
        _refuse(
          state.problem,
          reason: state.problem == WebPlayerState.wantsSignIn ? signIn : null,
        );
      case _Song.asked when state.started:
        _answer?.cancel();
        _phase = _Song.on;
        _tell();
        unawaited(_tellNext());
      case _Song.asked:
        break;
      case _Song.on when state.id != _id || state.ended:
        _end();
      case _Song.on:
        _waitsSince = state.waiting && !state.advert
            ? _waitsSince ?? _now()
            : null;
        final since = _waitsSince;
        if (since != null && _now().difference(since) > _stuckAfter) {
          _start = state.position;
          _waitsSince = null;
          // Some services let guests hear only the beginning.
          _refuse('it is stuck', reason: state.signedIn ? unreachable : signIn);
        } else {
          _tell();
        }
    }
  }

  void _end() {
    _phase = _Song.over;
    _tell({
      'token': _token,
      'finished': true,
      'position': _length.inMilliseconds,
      'duration': _length.inMilliseconds,
    });
  }

  /// How long the song was that is over, as the page is on the next one.
  Duration _length = Duration.zero;

  void _tell([Map<Object?, Object?> more = const {}]) {
    final player = _player, said = _said;
    if (player == null) return;
    if (_phase == _Song.on && said != null) _length = said.duration;
    _events.add({
      'connected': true,
      'deviceId': '$_prefix${player.id}',
      'deviceName': player.name,
      'service': player.service,
      'kind': kind,
      'revision': _revision,
      if (_phase == _Song.on && said != null) ...{
        'token': _token,
        'position': _position.inMilliseconds,
        'duration': said.duration.inMilliseconds,
        'state': _isPlaying ? 2 : 3,
      },
      ...more,
    });
  }
}
