import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/spotify_connect/connect_channel.dart';
import 'package:mornye/services/spotify_connect/connect_cluster.dart';
import 'package:mornye/services/spotify_connect/connect_here.dart';
import 'package:mornye/services/spotify_connect/connect_neighbours.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SpotifyConnect');

/// What the linked account lets this app do with its speakers.
class ConnectAccount {
  const ConnectAccount({required this.talk, required this.find, this.here});

  final ConnectTalk talk;

  /// The address of a song at Spotify, null for one it does not have.
  final Future<String?> Function(WantedSong song) find;

  /// Makes this phone one of the speakers; null where it cannot be one.
  final ConnectHere? here;
}

/// How far the song of the player has come on the speaker.
enum _Song {
  none,

  /// Known here, and the speaker has not been asked for it.
  held,

  /// Asked for, and the speaker has not said that it plays it.
  asked,

  /// On the speaker.
  on,

  /// The speaker has played it while this app did not listen.
  past,

  /// Its end has been told.
  over,
}

/// Plays the queue on a speaker, a television or another device that plays
/// Spotify by itself. It gets the songs by name, with the next ones, so that
/// it goes from one to the other without a gap; this app follows along.
///
/// Answers like the platform's sender for receivers, see `CastTransport`.
class SpotifyConnect {
  SpotifyConnect({
    ConnectChannel Function(ConnectTalk talk)? channel,
    ConnectNeighbours? neighbours,
    DateTime Function() now = DateTime.now,
  }) : _createChannel = channel ?? ((talk) => ConnectChannel(talk: talk)),
       _neighbours = neighbours ?? ConnectNeighbours(),
       _now = now;

  static final instance = SpotifyConnect();

  /// Marks the devices of this kind among all receivers.
  static const kind = 'spotify';
  static const _prefix = '$kind:';
  static const _nearby = '${_prefix}nearby:';

  /// This phone among the speakers.
  static const here = '${_prefix}here';

  /// Why a song or a speaker was no good, in the message of the error.
  static const notFound = 'SPOTIFY_SONG_NOT_FOUND';
  static const refused = 'SPOTIFY_CONNECT_REFUSED';
  static const unreachable = 'SPOTIFY_CONNECT_UNREACHABLE';
  static const grouped = 'SPOTIFY_CONNECT_GROUPED';

  /// The player of this phone wants a sign-in of its own first.
  static const signIn = 'SPOTIFY_PLAYER_SIGN_IN';

  /// It was signed in, and yet no device of the linked account.
  static const strange = 'SPOTIFY_PLAYER_STRANGE';

  /// How many of the next songs a speaker is given.
  static const songsAhead = 20;

  /// How long the start of a song waits for the names of the next ones.
  static const _aheadWithin = Duration(milliseconds: 1500);
  static const _playsWithin = Duration(seconds: 15);
  static const _goneAfter = Duration(seconds: 10);

  final ConnectChannel Function(ConnectTalk talk) _createChannel;
  final ConnectNeighbours _neighbours;
  final DateTime Function() _now;
  final _events = StreamController<Map<Object?, Object?>>.broadcast(sync: true);

  ConnectAccount? _account;
  ConnectChannel? _channel;
  final _following = <StreamSubscription<void>>[];
  bool _looking = false;

  String? _speaker;

  /// The device this phone is while its own player is open.
  String? _hereId;
  String _name = '';
  int _revision = 0;
  Timer? _gone;

  int _token = -1;
  _Song _phase = _Song.none;

  /// The song of the player and those after it, as the speaker has them.
  List<String> _uris = const [];

  /// What the speaker calls a song it plays under another address.
  final _aliases = <String, String>{};
  Future<List<String>> _ahead = Future.value(const []);
  Duration _start = Duration.zero;
  ConnectSong? _said;
  DateTime _saidAt = DateTime(0);

  /// When Spotify last told about the devices.
  DateTime _heardAt = DateTime(0);

  /// What the speaker was on when it was asked for another song.
  String _before = '';
  String _session = '';
  Timer? _answer;
  Timer? _tick;

  double? _volume;
  DateTime _volumeHeld = DateTime(0);
  double? _volumeWanted;
  bool _volumeGoing = false;

  /// Session snapshots and lists of devices, as a receiver's come.
  Stream<Map<Object?, Object?>> get events => _events.stream;

  /// Whether an account is linked that has speakers to offer.
  bool get offered => _account != null;
  bool get connected => _speaker != null;
  bool get _playsOnHere => _speaker != null && _speaker == _hereId;

  static bool owns(Object? deviceId) =>
      deviceId is String && deviceId.startsWith(_prefix);

  /// Takes the speakers of [account] from now on; none for null.
  void use(ConnectAccount? account) {
    if (_speaker != null) unawaited(_leave('the account was unlinked'));
    for (final following in _following) {
      unawaited(following.cancel());
    }
    _following.clear();
    _channel?.close();
    _channel = null;
    _account = account;
    if (account == null) return;
    final channel = _channel = _createChannel(account.talk);
    _following.add(channel.clusters.listen(_follow));
    if (account.here case final here?) {
      _following
        ..add(here.gone.listen((_) => _onHereGone()))
        ..add(here.unplugged.listen((_) => unawaited(_onUnplugged(here))));
    }
    if (_looking) unawaited(_look());
  }

  Future<Object?> invoke(String method, Map<String, Object?> given) async {
    switch (method) {
      case 'discover':
        given['on'] == true ? await _look() : _rest();
      case 'connect':
        await _connect('${given['deviceId']}');
      case 'disconnect':
        await _leave('asked to', pause: true);
      case 'load':
        await _load(given);
      case 'play':
        await _play();
      case 'pause' || 'stop':
        await _pause();
      case 'seek':
        await _seek(Duration(milliseconds: (given['position'] as num).toInt()));
      case 'volume':
        _setVolume((given['volume'] as num).toDouble());
      case 'position':
        return _position.inMilliseconds;
    }
    return null;
  }

  // The speakers

  Future<void> _look() async {
    _looking = true;
    final channel = _channel;
    if (channel == null) return;
    _neighbours.start(_tellDevices);
    try {
      await channel.open();
    } on Object catch (error) {
      _log.w('Spotify did not tell about the devices: $error');
    }
    _tellDevices();
  }

  void _rest() {
    _looking = false;
    _neighbours.stop();
    if (_speaker == null) _channel?.close();
  }

  void _tellDevices() {
    if (!_looking) return;
    final speakers = _channel?.last.speakers ?? const <ConnectSpeaker>[];
    final known = {
      for (final speaker in speakers) ...{speaker.id, speaker.name},
    };
    Map<String, Object?> row(String id, String name, String model) => {
      'id': id,
      'name': name,
      'model': model == name ? '' : model,
      'kind': kind,
    };
    _events.add({
      'devices': [
        if (_account?.here case final phone? when phone.offered)
          row(here, phone.name, phone.about),
        for (final speaker in speakers)
          if (speaker.id != _hereId)
            row('$_prefix${speaker.id}', speaker.name, speaker.model),
        for (final speaker in _neighbours.speakers)
          if (!known.contains(speaker.id) && !known.contains(speaker.name))
            row('$_nearby${speaker.id}', speaker.name, speaker.model),
      ],
    });
  }

  Never _fail(String message) =>
      throw PlatformException(code: 'SPOTIFY_CONNECT', message: message);

  Future<void> _connect(String deviceId) async {
    final channel = _channel;
    if (channel == null) _fail(unreachable);
    final ConnectSpeaker speaker;
    try {
      await channel.open();
      speaker = deviceId == here
          ? await _startHere(channel)
          : deviceId.startsWith(_nearby)
          ? await _signIn(channel, deviceId.substring(_nearby.length))
          : channel.last.speaker(deviceId.substring(_prefix.length)) ??
                _fail(unreachable);
    } on ServiceException catch (error) {
      _log.w('Spotify did not let the speaker play: $error');
      _fail(_reason(error));
    } on SpeakerGrouped {
      _fail(grouped);
    } on SpeakerRefused catch (error) {
      _log.w('$error');
      _fail(refused);
    }
    _forgetSong();
    _speaker = speaker.id;
    _name = _playsOnHere ? _account?.here?.name ?? '' : speaker.name;
    _volume = _playsOnHere ? null : speaker.volume;
    _revision++;
    _tell();
    // The buttons of the phone make it quieter than that.
    if (_playsOnHere) {
      _volumeWanted = 1;
      unawaited(_sendVolume());
    }
  }

  /// Signs a speaker of this network in to the account, as Spotify's own app
  /// does when one is chosen, and waits until it is among its devices.
  Future<ConnectSpeaker> _signIn(ConnectChannel channel, String id) async {
    final neighbour = _neighbours.find(id) ?? _fail(unreachable);
    await _account!.talk((client) => _neighbours.signIn(neighbour, client));
    return await _await(
          channel,
          (speaker) =>
              speaker.id == neighbour.id || speaker.name == neighbour.name,
        ) ??
        _fail(unreachable);
  }

  /// The first speaker that is [wanted], null when none comes in time.
  Future<ConnectSpeaker?> _await(
    ConnectChannel channel,
    bool Function(ConnectSpeaker speaker) wanted, {
    int tries = 20,
    Future<bool> Function()? stop,
  }) async {
    for (; tries > 0; tries--) {
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      if (!identical(channel, _channel)) return null;
      await channel.refresh();
      if (await stop?.call() ?? false) return null;
      for (final speaker in channel.last.speakers) {
        if (wanted(speaker)) return speaker;
      }
    }
    return null;
  }

  /// Opens the player of this phone and waits until it is among the devices.
  Future<ConnectSpeaker> _startHere(ConnectChannel channel) async {
    final phone = _account?.here ?? _fail(unreachable);
    if (!await phone.signedIn) _fail(signIn);
    await channel.refresh();
    final others = {for (final speaker in channel.last.speakers) speaker.id};
    var failed = false;
    final failing = phone.failed.listen((_) => failed = true);
    ConnectSpeaker? speaker;
    try {
      await phone.open();
      String? own;
      speaker = await _await(
        channel,
        (speaker) => own != null
            ? speaker.id.startsWith(own!)
            : !others.contains(speaker.id) &&
                  ConnectHere.isPlayer(speaker.name),
        tries: 30,
        stop: () async {
          own ??= await phone.device;
          return failed;
        },
      );
    } finally {
      unawaited(failing.cancel());
      _hereId = speaker?.id;
      if (speaker == null) await phone.close();
    }
    if (speaker != null) return speaker;
    if (failed || !identical(channel, _channel)) _fail(unreachable);
    // Its sign-in has run out or is that of another account.
    await phone.forget();
    _fail(strange);
  }

  void _onHereGone() {
    if (_playsOnHere) unawaited(_leave('the player of this phone stopped'));
  }

  /// The player is silent already. It pauses, and may be heard again then.
  Future<void> _onUnplugged(ConnectHere phone) async {
    if (!_playsOnHere) return;
    try {
      await _pause();
      await phone.speakUp();
    } on Object catch (error) {
      _log.w('The player of this phone did not pause: $error');
      await _leave('it could not be paused');
    }
  }

  static String _reason(ServiceException error) => switch (error.problem) {
    ServiceProblem.offline ||
    ServiceProblem.slow ||
    ServiceProblem.busy => unreachable,
    _ => refused,
  };

  Future<void> _leave(String why, {bool pause = false}) async {
    if (_speaker == null) return;
    final phone = _playsOnHere ? _account?.here : null;
    final stops =
        phone == null &&
        pause &&
        _phase == _Song.on &&
        (_said?.playing ?? false);
    final speaker = _speaker!;
    _forgetSong();
    _gone?.cancel();
    _gone = null;
    _speaker = null;
    if (phone != null) {
      _hereId = null;
      unawaited(phone.close());
    }
    _events.add({'connected': false, 'reason': why});
    if (stops) {
      try {
        await _account?.talk<void>((c) => c.connectCommand(speaker, 'pause'));
      } on Object catch (error) {
        _log.w('The speaker was left playing: $error');
      }
    }
    if (!_looking && _speaker == null) _channel?.close();
  }

  // The song

  void _forgetSong() {
    _token = -1;
    _phase = _Song.none;
    _uris = const [];
    _aliases.clear();
    _said = null;
    _session = '';
    _answer?.cancel();
    _tick?.cancel();
    _tick = null;
  }

  Future<void> _load(Map<String, Object?> given) async {
    final account = _account;
    if (account == null) _fail(unreachable);
    final token = _token = given['token']! as int;
    // Only a song that follows the last one can be there already: one the
    // person chose starts anew.
    final follows = _phase == _Song.over;
    _phase = _Song.held;
    _start = Duration.zero;
    _answer?.cancel();
    final next = given['next'] as List<WantedSong>? ?? const [];
    final String? uri;
    try {
      uri = await account.find(given['song']! as WantedSong);
    } on ServiceException catch (error) {
      _fail(_reason(error));
    }
    if (token != _token) return;
    if (uri == null) _fail(notFound);
    _ahead = _findAhead(account, next, token);
    final song = _playsHere ? _channel!.last.song : null;
    final wanted = _uris.indexOf(uri), there = _placeOf(song);
    if (follows && wanted >= 0 && there >= wanted) {
      // The speaker went on by itself, perhaps further than one song.
      _uris = _uris.sublist(wanted);
      _phase = there == wanted ? _Song.on : _Song.past;
      if (_phase == _Song.on) _hear(song!, at: _heardAt);
      return;
    }
    _uris = [uri];
  }

  /// The addresses of the [songs], up to the first Spotify does not have.
  /// Those found are there for the next start too.
  Future<List<String>> _findAhead(
    ConnectAccount account,
    List<WantedSong> songs,
    int token,
  ) async {
    final found = <String>[];
    final answer = Completer<List<String>>();
    final limit = Timer(_aheadWithin, () {
      if (!answer.isCompleted) answer.complete(List.of(found));
    });
    unawaited(() async {
      try {
        for (final song in songs) {
          if (token != _token || _speaker == null) break;
          final uri = await account.find(song);
          if (uri == null) break;
          found.add(uri);
        }
      } on Object catch (error) {
        _log.w('The next songs were not found: $error');
      }
      limit.cancel();
      if (!answer.isCompleted) answer.complete(found);
    }());
    return answer.future;
  }

  bool get _playsHere => _speaker != null && _channel?.last.active == _speaker;

  /// Where [song] stands among those the speaker was given, -1 for none.
  int _placeOf(ConnectSong? song) =>
      song == null ? -1 : _uris.indexOf(_aliases[song.uri] ?? song.uri);

  Future<void> _command(String endpoint, [Map<String, Object?>? more]) async {
    final speaker = _speaker, account = _account;
    if (speaker == null || account == null) _fail(unreachable);
    try {
      await account.talk(
        (client) => client.connectCommand(speaker, endpoint, more ?? const {}),
      );
    } on ServiceException catch (error) {
      _log.w('The speaker did not take "$endpoint": $error');
      _fail(_reason(error));
    }
  }

  Future<void> _play() async {
    switch (_phase) {
      case _Song.none || _Song.asked:
        return;
      case _Song.past:
        // Lets the player catch up with the speaker, once it has heard that
        // the song plays.
        final token = _token;
        Timer.run(() {
          if (token == _token && _phase == _Song.past) _end();
        });
      case _Song.on:
        final said = _said;
        if (said == null || said.playing) return;
        await _command('resume');
        _pretend(playing: true);
      case _Song.held || _Song.over:
        await _ask();
    }
  }

  Future<void> _ask() async {
    final token = _token, speaker = _speaker, account = _account;
    if (speaker == null || account == null) _fail(unreachable);
    _phase = _Song.asked;
    final ahead = await _ahead;
    if (token != _token || _phase != _Song.asked) return;
    _uris = [_uris.first, ...ahead];
    _aliases.clear();
    _session = '';
    final there = _channel!.last;
    _before = there.active == speaker ? there.song?.uri ?? '' : '';
    try {
      await account.talk((client) async {
        if (there.active != speaker) {
          try {
            await client.connectWake(speaker);
          } on ServiceException catch (error) {
            // There may be nothing to take over from anyone.
            _log.i('The speaker was not woken: $error');
          }
        }
        await client.connectPlay(speaker, _uris, position: _start);
      });
    } on ServiceException catch (error) {
      _log.w('The speaker did not take the song: $error');
      if (token == _token) _phase = _Song.held;
      _fail(_reason(error));
    }
    if (token != _token || _phase != _Song.asked) return;
    _answer?.cancel();
    _answer = Timer(_playsWithin, () {
      if (token != _token || _phase != _Song.asked) return;
      _phase = _Song.held;
      _tell({'token': token, 'failed': true});
    });
    unawaited(_neighbours.nudge(speaker, _name));
  }

  Future<void> _pause() async {
    if (_phase == _Song.asked) {
      // It may start any moment.
      _phase = _Song.held;
      await _command('pause').catchError((Object _) {});
    } else if (_phase == _Song.on && (_said?.playing ?? false)) {
      await _command('pause');
      _pretend(playing: false);
    }
  }

  Future<void> _seek(Duration position) async {
    if (_phase == _Song.on) {
      await _command('seek_to', {'value': position.inMilliseconds});
      _pretend(position: position);
      return;
    }
    if (_phase == _Song.over || _phase == _Song.past) _phase = _Song.held;
    _start = position;
  }

  /// Shows what was asked for until the speaker says so itself.
  void _pretend({bool? playing, Duration? position, bool waiting = false}) {
    final said = _said;
    if (said == null) return;
    _hear(
      ConnectSong(
        uri: said.uri,
        position: position ?? _position,
        duration: said.duration,
        playing: playing ?? said.playing,
        waiting: waiting,
        session: said.session,
      ),
    );
  }

  Duration get _position {
    final said = _said;
    if (said == null) return _start;
    if (!said.playing || said.waiting) return said.position;
    final now = said.position + _now().difference(_saidAt);
    return said.duration > Duration.zero && now > said.duration
        ? said.duration
        : now;
  }

  void _hear(ConnectSong song, {DateTime? at}) {
    _said = song;
    _saidAt = at ?? _now();
    final ticks = _phase == _Song.on && song.playing;
    if (!ticks) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    }
    _tell();
  }

  void _onTick() {
    _tell();
    final said = _said;
    if (said == null || said.duration <= Duration.zero) return;
    final late = said.position + _now().difference(_saidAt) - said.duration;
    // The news of the next song did not come.
    if (late >= const Duration(seconds: 4) &&
        late < const Duration(seconds: 5)) {
      unawaited(_channel?.refresh().catchError((Object _) {}));
    }
  }

  void _end() {
    if (_phase == _Song.over || _phase == _Song.none) return;
    _phase = _Song.over;
    _tick?.cancel();
    _tick = null;
    _tell({
      'token': _token,
      'finished': true,
      'position': (_said?.duration ?? Duration.zero).inMilliseconds,
      'duration': (_said?.duration ?? Duration.zero).inMilliseconds,
    });
  }

  void _follow(ConnectCluster cluster) {
    _heardAt = _now();
    _tellDevices();
    final id = _speaker;
    if (id == null) return;
    final speaker = cluster.speaker(id);
    if (speaker == null) {
      _gone ??= Timer(_goneAfter, () => _leave('the speaker is gone'));
      return;
    }
    _gone?.cancel();
    _gone = null;
    if (_now().isAfter(_volumeHeld) && !_playsOnHere) _volume = speaker.volume;
    final song = cluster.song;
    switch (_phase) {
      case _Song.none || _Song.held || _Song.past || _Song.over:
        _tell();
      case _Song.asked:
        if (cluster.active == id && song != null) _awaitSong(song);
      case _Song.on:
        if (cluster.active == id && song != null) {
          _followSong(song);
        } else if (cluster.active.isNotEmpty && cluster.active != id) {
          unawaited(_leave('the music went to another device'));
        } else if (_nearEnd) {
          _end();
        } else {
          _pretend(playing: false);
        }
    }
  }

  /// Waits for the song that was asked for: until then the speaker still
  /// tells about the one before.
  void _awaitSong(ConnectSong song) {
    if (song.advert) {
      // The song comes after it, however long that takes.
      _answer?.cancel();
      return;
    }
    if (_placeOf(song) < 0) {
      if (song.uri == _before || song.added) return;
      // Spotify plays some songs from another album than the one asked for.
      _aliases[song.uri] = _uris.first;
    }
    _answer?.cancel();
    _phase = _Song.on;
    _session = song.session;
    _hear(song);
  }

  void _followSong(ConnectSong song) {
    if (song.advert) return _pretend(playing: song.playing, waiting: true);
    var place = _placeOf(song);
    if (place < 0 && !song.added) {
      if (song.session != _session) {
        // Somebody chose something else for the speaker.
        unawaited(_leave('the speaker plays something else'));
        return;
      }
      if (_uris.length > 1) _aliases[song.uri] = _uris[1];
      place = 1;
    }
    if (place < 0) {
      // Out of songs, it goes on with some of its own.
      unawaited(_command('pause').catchError((Object _) {}));
      _end();
    } else if (place > 0 || _endedBy(song)) {
      _end();
    } else {
      _hear(song);
    }
  }

  /// Whether the song was playing its last seconds.
  bool get _nearEnd {
    final said = _said;
    return said != null &&
        said.playing &&
        said.duration > Duration.zero &&
        said.duration - _position < const Duration(seconds: 3);
  }

  /// Whether the speaker came to the end of the song and stands at the
  /// start of it, or plays it again.
  bool _endedBy(ConnectSong song) =>
      _nearEnd &&
      (song.position < const Duration(seconds: 3) ||
          !song.playing &&
              song.duration - song.position < const Duration(seconds: 2));

  // The volume

  void _setVolume(double volume) {
    if (_volume == null) return;
    _volume = volume;
    _volumeHeld = _now().add(const Duration(milliseconds: 1500));
    _volumeWanted = volume;
    _tell();
    if (!_volumeGoing) unawaited(_sendVolume());
  }

  /// Sends one level after the other, and of many only the last.
  Future<void> _sendVolume() async {
    _volumeGoing = true;
    try {
      while (_volumeWanted != null) {
        final wanted = _volumeWanted!, speaker = _speaker;
        _volumeWanted = null;
        if (speaker == null) return;
        await _account?.talk<void>((c) => c.connectVolume(speaker, wanted));
      }
    } on Object catch (error) {
      _log.w('The speaker did not take the volume: $error');
      _volumeHeld = DateTime(0);
    } finally {
      _volumeGoing = false;
    }
  }

  void _tell([Map<Object?, Object?> more = const {}]) {
    final speaker = _speaker;
    if (speaker == null) return;
    final said = _said;
    _events.add({
      'connected': true,
      'deviceId': _playsOnHere ? here : '$_prefix$speaker',
      'deviceName': _name,
      'kind': kind,
      'revision': _revision,
      'volume': ?_volume,
      if (_phase == _Song.on && said != null) ...{
        'token': _token,
        'position': _position.inMilliseconds,
        'duration': said.duration.inMilliseconds,
        'state': said.playing ? 2 : 3,
      },
      ...more,
    });
  }
}
