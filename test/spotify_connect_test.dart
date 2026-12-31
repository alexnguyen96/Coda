import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/song_speakers.dart';
import 'package:mornye/services/wanted_song.dart';
import 'package:mornye/services/spotify_connect/connect_channel.dart';
import 'package:mornye/services/spotify_connect/connect_neighbours.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';

import 'support/fake_connect.dart';
import 'support/fake_neighbourhood.dart';

WantedSong _song(String name) =>
    (title: name, artist: 'Ann', isrc: '', seconds: 200, source: 'song:$name');

/// A player that has put its queue on a speaker.
class _Player {
  _Player(this.async) {
    spotify.now = () => async.getClock(DateTime(2026)).now();
    connect = SpotifyConnect(
      channel: (talk) => ConnectChannel(
        talk: talk,
        dial: spotify.dial,
        now: () => async.getClock(DateTime(2026)).now(),
      ),
      neighbours: ConnectNeighbours(
        browser: (_) => neighbourhood,
        client: neighbourhood.client,
        wait: Future<void>.delayed,
      ),
      now: () => async.getClock(DateTime(2026)).now(),
    )..events.listen(events.add);
    connect.use(ConnectAccount(talk: spotify.talk, find: _find));
  }

  final FakeAsync async;
  final spotify = FakeConnect();
  final neighbourhood = FakeNeighbourhood();
  late final SpotifyConnect connect;
  final events = <Map<Object?, Object?>>[];

  /// How long it takes to find a song.
  Duration search = Duration.zero;

  Future<String?> _find(WantedSong song) => Future.delayed(
    search,
    () => song.title == 'Unknown' ? null : 'spotify:track:${song.title}',
  );

  int token = 0;

  /// Runs [call] and what follows from it.
  Object? run(Future<Object?> Function() call) {
    Object? problem;
    unawaited(call().then((_) {}, onError: (Object e) => problem = e));
    settle();
    return problem;
  }

  void settle([Duration time = const Duration(milliseconds: 20)]) =>
      async.elapse(time);

  Object? ask(String method, [Map<String, Object?> given = const {}]) =>
      run(() => connect.invoke(method, given));

  Object? load(String name, {List<String> next = const []}) => ask('load', {
    'token': ++token,
    'song': _song(name),
    'next': [for (final name in next) _song(name)],
  });

  /// Loads and plays a song, which the speaker then does.
  void play(String name, {List<String> next = const []}) {
    expect(load(name, next: next), isNull);
    expect(ask('play'), isNull);
    spotify.plays('spotify:track:$name');
    settle();
  }

  void choose([String id = 'spotify:kitchen']) =>
      expect(ask('connect', {'deviceId': id}), isNull);

  Map<Object?, Object?> get last => events.last;
  int get finishes => events.where((e) => e['finished'] == true).length;
}

void main() {
  void trial(String what, void Function(_Player player) body) => test(
    what,
    () => fakeAsync((async) {
      final player = _Player(async);
      body(player);
      player.connect.use(null);
      async.elapse(const Duration(seconds: 40));
    }),
  );

  trial('lists the devices of the account that play', (player) {
    expect(player.connect.offered, isTrue);
    player.ask('discover', {'on': true});
    expect(player.last['devices'], [
      {
        'id': 'spotify:den',
        'name': 'Den',
        'model': 'Speaker One',
        'kind': 'spotify',
      },
      {
        'id': 'spotify:kitchen',
        'name': 'Kitchen',
        'model': 'Speaker One',
        'kind': 'spotify',
      },
    ]);
    final joined = player.spotify.asked.last;
    expect(joined.method, 'PUT');
    expect(joined.url.path, '/connect-state/v1/devices/thisphone');
    expect(joined.headers['x-spotify-connection-id'], 'line-1');

    // One that comes along shows too.
    player.spotify.devices['bath'] = ('Bath', 0.2);
    player.spotify.push();
    player.settle();
    expect(player.last['devices'], hasLength(3));

    player.ask('discover', {'on': false});
    player.settle(const Duration(minutes: 2));
    expect(player.spotify.lines, 1);
  });

  trial('gives a speaker the song and the next ones', (player) {
    player.choose();
    expect(player.last, containsPair('deviceName', 'Kitchen'));
    expect(player.last['volume'], closeTo(0.5, 0.001));
    player.load('A', next: ['B', 'C']);
    player.ask('seek', {'position': 61000});
    expect(player.spotify.told, isEmpty);

    player.ask('play');
    // It did not play before, so it is woken first.
    expect(player.spotify.told, ['transfer kitchen', 'play kitchen']);
    expect(player.spotify.played, [
      'spotify:track:A',
      'spotify:track:B',
      'spotify:track:C',
    ]);
    expect(
      player.spotify.lastCommand['options'],
      containsPair('seek_to', 61000),
    );

    // Until the speaker says so, nothing plays.
    expect(player.last['token'], isNull);
    player.spotify.plays('spotify:track:A', at: 61000);
    player.settle();
    expect(player.last, containsPair('token', 1));
    expect(player.last, containsPair('state', 2));
    expect(player.last, containsPair('duration', 200000));
    player.settle(const Duration(seconds: 3));
    expect(player.last['position'], inInclusiveRange(63000, 64100));
  });

  trial('the speaker goes on by itself and the player follows', (player) {
    player.choose();
    player.play('A', next: ['B', 'C']);
    final commands = player.spotify.told.length;

    player.settle(const Duration(seconds: 200));
    player.spotify.plays('spotify:track:B');
    player.settle();
    expect(player.finishes, 1);
    expect(player.last, containsPair('token', 1));

    player.load('B', next: ['C']);
    player.ask('play');
    expect(player.last, containsPair('token', 2));
    expect(player.last, containsPair('state', 2));
    expect(player.spotify.told, hasLength(commands));
    expect(player.finishes, 1);
  });

  trial('catches up with a speaker that went on for long', (player) {
    player.choose();
    player.play('A', next: ['B', 'C', 'D']);
    player.spotify.plays('spotify:track:C', at: 5000);
    player.settle();
    expect(player.finishes, 1);

    // B has played meanwhile.
    player.load('B', next: ['C', 'D']);
    player.ask('play');
    expect(player.finishes, 2);
    player.load('C', next: ['D']);
    player.ask('play');
    expect(player.finishes, 2);
    expect(player.last, containsPair('token', 3));
    expect(player.last['position'], greaterThanOrEqualTo(5000));
    expect(player.spotify.told, ['transfer kitchen', 'play kitchen']);
  });

  trial('a song the person chose starts anew', (player) {
    player.choose();
    player.play('A', next: ['B']);
    player.settle(const Duration(seconds: 50));
    player.ask('stop');
    player.load('A', next: ['B']);
    player.ask('play');
    expect(player.spotify.told, [
      'transfer kitchen',
      'play kitchen',
      'pause kitchen',
      'play kitchen',
    ]);
    // What it says about the time before does not count.
    player.spotify.plays('spotify:track:A', at: 0, session: 'two');
    player.settle();
    expect(player.last, containsPair('token', 2));
    expect(player.finishes, 0);
  });

  trial('ends with the last song and quiets what comes after', (player) {
    player.choose();
    player.play('A');
    player.settle(const Duration(seconds: 199));
    player.spotify.plays('spotify:track:other', by: 'autoplay');
    player.settle();
    expect(player.finishes, 1);
    expect(player.spotify.told.last, 'pause kitchen');
    expect(player.connect.connected, isTrue);
  });

  trial('ends when the speaker stands at the start of the song', (player) {
    player.choose();
    player.play('A');
    player.settle(const Duration(seconds: 199));
    player.spotify.plays('spotify:track:A', playing: false);
    player.settle();
    expect(player.finishes, 1);

    // The same song once more plays from its start.
    player.ask('seek', {'position': 0});
    player.ask('play');
    expect(player.spotify.told.last, 'play kitchen');
  });

  trial('a pause at the speaker is a pause here', (player) {
    player.choose();
    player.play('A');
    player.settle(const Duration(seconds: 30));
    player.spotify.plays('spotify:track:A', at: 30000, playing: false);
    player.settle(const Duration(seconds: 5));
    expect(player.last, containsPair('state', 3));
    expect(player.last, containsPair('position', 30000));
    expect(player.finishes, 0);

    player.ask('play');
    expect(player.spotify.told.last, 'resume kitchen');
    expect(player.last, containsPair('state', 2));
    player.ask('pause');
    expect(player.spotify.told.last, 'pause kitchen');
    player.ask('seek', {'position': 90000});
    expect(player.spotify.told.last, 'seek_to kitchen');
    expect(player.spotify.lastCommand['value'], 90000);
    expect(player.last, containsPair('position', 90000));
  });

  trial('knows a song Spotify plays from another album', (player) {
    player.choose();
    player.load('A', next: ['B']);
    player.ask('play');
    player.spotify.plays('spotify:track:A-elsewhere');
    player.settle();
    expect(player.last, containsPair('token', 1));
    player.spotify.plays('spotify:track:B-elsewhere');
    player.settle();
    expect(player.finishes, 1);
    player.load('B');
    player.ask('play');
    expect(player.last, containsPair('token', 2));
    expect(player.connect.connected, isTrue);
  });

  trial('lets go when somebody else uses the speaker', (player) {
    player.choose();
    player.play('A', next: ['B']);
    final commands = player.spotify.told.length;
    player.spotify.plays('spotify:track:theirs', session: 'theirs');
    player.settle();
    expect(player.connect.connected, isFalse);
    expect(player.last, containsPair('connected', false));
    expect(player.spotify.told, hasLength(commands));

    player.choose();
    player.play('A', next: ['B']);
    player.spotify.plays('spotify:track:A', on: 'den');
    player.settle();
    expect(player.connect.connected, isFalse);
  });

  trial('a speaker that is gone for long is let go', (player) {
    player.choose();
    player.play('A');
    final kitchen = player.spotify.devices.remove('kitchen')!;
    player.spotify.push();
    player.settle(const Duration(seconds: 5));
    player.spotify.devices['kitchen'] = kitchen;
    player.spotify.push();
    player.settle(const Duration(seconds: 20));
    expect(player.connect.connected, isTrue);

    player.spotify.devices.remove('kitchen');
    player.spotify.push();
    player.settle(const Duration(seconds: 11));
    expect(player.connect.connected, isFalse);
  });

  trial('the loss of a speaker does not end the one chosen after it', (player) {
    player.choose();
    player.play('A');
    player.spotify.devices.remove('kitchen');
    player.spotify.push();
    player.settle(const Duration(seconds: 5));
    player.choose('spotify:den');
    player.settle(const Duration(seconds: 6));
    expect(player.connect.connected, isTrue);
    expect(player.last['deviceId'], 'spotify:den');
  });

  trial('says why a song or a speaker is no good', (player) {
    player.choose();
    expect(
      player.load('Unknown'),
      isA<PlatformException>().having(
        (e) => e.message,
        'message',
        SongSpeakers.notFound,
      ),
    );

    player.load('A');
    player.spotify.answer = (request) =>
        request.url.path.contains('/player/command/')
        ? http.Response('{"error":"restricted"}', 403)
        : null;
    expect(
      player.ask('play'),
      isA<PlatformException>().having(
        (e) => e.message,
        'message',
        SpotifyConnect.refused,
      ),
    );
    player.spotify.answer = null;
    expect(
      player.ask('connect', {'deviceId': 'spotify:nowhere'}),
      isA<PlatformException>().having(
        (e) => e.message,
        'message',
        SpotifyConnect.unreachable,
      ),
    );
  });

  trial('a speaker that never plays the song fails', (player) {
    player.choose();
    player.load('A');
    player.ask('play');
    player.settle(const Duration(seconds: 16));
    expect(player.last, containsPair('failed', true));
    expect(player.last, containsPair('token', 1));
  });

  trial('starts with the names found in time', (player) {
    player.choose();
    player.search = const Duration(milliseconds: 400);
    player.ask('load', {
      'token': 1,
      'song': _song('A'),
      'next': [for (var i = 0; i < 20; i++) _song('N$i')],
    });
    player.settle(const Duration(milliseconds: 400));
    player.ask('play');
    expect(player.spotify.told, isEmpty);
    player.settle(const Duration(seconds: 2));
    expect(player.spotify.played.length, inInclusiveRange(3, 5));

    // Paused before it began, it does not begin.
    player.load('B', next: ['M1', 'M2', 'M3', 'M4', 'M5']);
    player.settle(const Duration(milliseconds: 500));
    final played = player.spotify.told.length;
    player.ask('play');
    player.ask('pause');
    player.settle(const Duration(seconds: 3));
    expect(player.spotify.told.skip(played), everyElement('pause kitchen'));
  });

  trial('sends of many volumes the last', (player) {
    player.choose();
    for (final volume in [0.6, 0.7, 0.8, 0.9]) {
      unawaited(player.connect.invoke('volume', {'volume': volume}));
    }
    expect(player.last, containsPair('volume', 0.9));
    player.settle();
    final sent = [
      for (final request in player.spotify.asked)
        if (request.url.path.contains('/connect/volume/'))
          (jsonDecode(request.body) as Map)['volume'],
    ];
    expect(sent.last, (0.9 * 65535).round());
    expect(sent.length, lessThanOrEqualTo(2));
    // An old answer does not move it back.
    player.spotify.push();
    player.settle();
    player.connect.invoke('volume', {'volume': 0.9});
    expect(player.last, containsPair('volume', 0.9));

    player.choose('spotify:den');
    expect(player.last.containsKey('volume'), isFalse);
  });

  trial('comes back after the line broke', (player) {
    player.choose();
    player.play('A', next: ['B']);
    player.spotify.drop();
    player.settle(const Duration(seconds: 3));
    expect(player.spotify.lines, 2);
    player.spotify.plays('spotify:track:B');
    player.settle();
    expect(player.finishes, 1);
  });

  trial('answers those who take it for a player', (player) {
    player.ask('discover', {'on': true});
    player.spotify
      ..say({
        'type': 'request',
        'key': 'k1',
        'message_ident': 'hm://connect-state/v1/player/command',
        'payload': {'compressed': ''},
      })
      ..say({'type': 'ping'})
      ..say('nonsense');
    player.settle();
    expect(player.spotify.sent, [
      {
        'type': 'reply',
        'key': 'k1',
        'payload': {'success': false},
      },
      {'type': 'pong'},
    ]);
  });

  trial('stopping quiets the speaker, unlinking ends it', (player) {
    player.choose();
    player.play('A');
    player.ask('disconnect');
    expect(player.connect.connected, isFalse);
    expect(player.spotify.told.last, 'pause kitchen');

    player.choose();
    player.connect.use(null);
    expect(player.connect.offered, isFalse);
    expect(player.connect.connected, isFalse);
    expect(
      player.ask('connect', {'deviceId': 'spotify:kitchen'}),
      isA<PlatformException>(),
    );
  });

  trial('without Spotify the list is empty', (player) {
    player.spotify.answer = (_) =>
        throw const ServiceException(ServiceProblem.signedOut);
    player.ask('discover', {'on': true});
    expect(player.last['devices'], isEmpty);
  });

  // Speakers of this network

  void meet(_Player player, String takes, {Map<String, Object?>? more}) {
    player.neighbourhood.add('Hall', {
      'status': 101,
      'deviceID': 'hall',
      'remoteName': 'Hall',
      'clientID': 'an-app',
      'tokenType': takes,
      'brandDisplayName': 'Example',
      'modelDisplayName': 'One',
      'publicKey': 'a2V5',
      ...?more,
    });
    player.ask('discover', {'on': true});
    player.settle(const Duration(seconds: 1));
  }

  trial('a speaker nearby is listed once', (player) {
    meet(player, 'accesstoken');
    expect((player.last['devices'] as List?)?.last, {
      'id': 'spotify:nearby:hall',
      'name': 'Hall',
      'model': 'One',
      'kind': 'spotify',
    });
    player.spotify.devices['hall'] = ('Hall', 0.4);
    player.spotify.push();
    player.settle();
    expect(
      [
        for (final device in player.last['devices']! as List)
          (device as Map)['id'],
      ],
      ['spotify:den', 'spotify:hall', 'spotify:kitchen'],
    );
  });

  trial('a speaker nearby is signed in with a pass', (player) {
    meet(player, 'accesstoken');
    player.spotify.answer = (request) {
      if (request.url.path != '/device-auth/v1/refresh') return null;
      expect(jsonDecode(request.body), {
        'clientId': 'an-app',
        'deviceId': 'hall',
      });
      return http.Response('{"accessToken":"for the hall"}', 200);
    };
    player.neighbourhood.signedIn = () =>
        player.spotify.devices['hall'] = ('Hall', 0.4);
    Object? problem;
    unawaited(
      player.connect
          .invoke('connect', {'deviceId': 'spotify:nearby:hall'})
          .then((_) {}, onError: (Object e) => problem = e),
    );
    player.settle(const Duration(seconds: 3));
    expect(problem, isNull);
    final sent = player.neighbourhood.signIns.single;
    expect(sent['blob'], 'for the hall');
    expect(sent['tokenType'], 'accesstoken');
    expect(sent['userName'], 'ann');
    expect(player.last, containsPair('deviceId', 'spotify:hall'));
  });

  trial('a speaker that takes a code gets a new one until it is ready', (
    player,
  ) {
    meet(
      player,
      'authorization_code',
      more: {'brandDisplayName': 'Sonos', 'availability': 'NOT-LOADED'},
    );
    var codes = 0;
    player.spotify.answer = (request) {
      if (request.url.host != 'accounts.spotify.com') return null;
      expect(request.bodyFields['subject_token'], 'pass');
      expect(
        request.bodyFields['audience'],
        '9b377073ea334637b1406f329ce005de',
      );
      return http.Response(
        jsonEncode({
          'access_token': 'code-${++codes}',
          'issued_token_type': 'urn:spotify:params:oauth:authorization_code',
        }),
        200,
      );
    };
    player.neighbourhood
      ..says = [101, 202, 202, 101]
      ..signedIn = () => player.spotify.devices['hall'] = ('Hall', 0.4);
    Object? problem;
    unawaited(
      player.connect
          .invoke('connect', {'deviceId': 'spotify:nearby:hall'})
          .then((_) {}, onError: (Object e) => problem = e),
    );
    // It is loaded a little later.
    player.settle(const Duration(seconds: 2));
    player.neighbourhood.devices['Hall']!['availability'] = '';
    player.settle(const Duration(seconds: 6));
    expect(problem, isNull);
    expect(
      [for (final sent in player.neighbourhood.signIns) sent['blob']],
      ['', 'code-1', 'code-1', 'code-2'],
    );
    expect(player.last, containsPair('deviceId', 'spotify:hall'));
  });

  trial('a speaker in a group says so', (player) {
    meet(player, 'authorization_code');
    player.spotify.answer = (request) =>
        request.url.host == 'accounts.spotify.com'
        ? http.Response('{"access_token":"code"}', 200)
        : null;
    player.neighbourhood.status = 500;
    expect(
      player.ask('connect', {'deviceId': 'spotify:nearby:hall'}),
      isA<PlatformException>().having(
        (e) => e.message,
        'message',
        SpotifyConnect.grouped,
      ),
    );
  });

  test('a sign-in goes to this network only', () {
    for (final address in [
      '192.168.1.4',
      '10.0.0.2',
      '172.20.1.1',
      'fd00::1',
    ]) {
      expect(ConnectNeighbours.isNearby(address), isTrue, reason: address);
    }
    for (final address in [
      '8.8.8.8',
      '172.32.1.1',
      '127.0.0.1',
      '2001:db8::1',
      'speaker.example',
    ]) {
      expect(ConnectNeighbours.isNearby(address), isFalse, reason: address);
    }
  });
}
