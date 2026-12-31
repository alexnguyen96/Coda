import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/spotify_connect/connect_channel.dart';
import 'package:mornye/services/spotify_connect/connect_cluster.dart';
import 'package:mornye/services/spotify_connect/connect_here.dart';
import 'package:mornye/services/spotify_connect/connect_neighbours.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';

import 'support/fake_connect.dart';
import 'support/fake_neighbourhood.dart';
import 'support/fake_player_page.dart';

const _own = 'abcdef0123456789abcdef0123456789';
const _browser = 'Web Player (Chrome)';

/// A phone whose own player can be one of the speakers.
class _Phone {
  _Phone(this.async) {
    DateTime now() => async.getClock(DateTime(2026)).now();
    spotify.now = now;
    connect = SpotifyConnect(
      channel: (talk) =>
          ConnectChannel(talk: talk, dial: spotify.dial, now: now),
      neighbours: ConnectNeighbours(browser: (_) => FakeNeighbourhood()),
      now: now,
    )..events.listen(events.add);
    connect.use(
      ConnectAccount(
        talk: spotify.talk,
        find: (song) async => 'spotify:track:${song.title}',
        here: ConnectHere(name: 'This phone', about: 'Player', page: page),
      ),
    );
  }

  final FakeAsync async;
  final spotify = FakeConnect();
  final page = FakePlayerPage();
  late final SpotifyConnect connect;
  final events = <Map<Object?, Object?>>[];
  Map<Object?, Object?> get last => events.last;
  int token = 0;

  Object? ask(String method, [Map<String, Object?> given = const {}]) {
    Object? problem;
    unawaited(
      connect
          .invoke(method, given)
          .then((_) {}, onError: (Object error) => problem = error),
    );
    settle();
    return problem;
  }

  void settle([Duration time = const Duration(milliseconds: 20)]) =>
      async.elapse(time);

  /// Asks for this phone, and says how that ended after [time].
  Object? choose([Duration time = const Duration(minutes: 1)]) {
    Object? problem;
    unawaited(
      connect
          .invoke('connect', const {'deviceId': SpotifyConnect.here})
          .then((_) {}, onError: (Object error) => problem = error),
    );
    settle(time);
    return problem;
  }

  /// Signed in, with a player that becomes a device once it is open.
  void ready({bool tells = true}) {
    page.cookies.add(ConnectHere.pass);
    page.opened = (_) {
      spotify.devices[_own] = (_browser, 0.3);
      if (tells) {
        page.answer = (_) =>
            'https://one.example.invalid/connect-state/v1/devices/hobs_$_own';
      }
    };
  }

  void play(String name, {List<String> next = const []}) {
    WantedSong song(String name) =>
        (title: name, artist: 'Ann', isrc: '', seconds: 200, source: name);
    ask('load', {
      'token': ++token,
      'song': song(name),
      'next': [for (final name in next) song(name)],
    });
    ask('play');
    spotify.plays('spotify:track:$name', on: _own);
    settle();
  }

  /// The speakers in the list, by their id.
  List<Object?> get listed => [
    for (final row in (last['devices']! as List).cast<Map<Object?, Object?>>())
      row['id'],
  ];

  int get finishes => events.where((e) => e['finished'] == true).length;
}

Matcher _says(String message) =>
    isA<PlatformException>().having((e) => e.message, 'message', message);

void main() {
  void trial(String what, void Function(_Phone phone) body) => test(
    what,
    () => fakeAsync((async) {
      final phone = _Phone(async);
      body(phone);
      phone.connect.use(null);
      async.elapse(const Duration(minutes: 1));
    }),
  );

  trial('comes first in the list where there is a player', (phone) {
    phone.ask('discover', {'on': true});
    expect((phone.last['devices']! as List).first, {
      'id': 'spotify:here',
      'name': 'This phone',
      'model': 'Player',
      'kind': 'spotify',
    });
    phone.page.offered = false;
    phone.ask('discover', {'on': true});
    expect(phone.listed.first, 'spotify:den');
  });

  trial('asks for a sign-in of its own first', (phone) {
    expect(phone.choose(), _says(SpotifyConnect.signIn));
    expect(phone.page.done, isEmpty);
  });

  trial('plays with the player once it is among the devices', (phone) {
    phone.ready();
    // The same browser on a computer is not this phone.
    phone.spotify.devices['computer'] = (_browser, 0.4);
    expect(phone.choose(), isNull);
    expect(phone.page.done, ['open open.spotify.com']);
    expect(phone.last, containsPair('deviceId', SpotifyConnect.here));
    expect(phone.last, containsPair('deviceName', 'This phone'));
    // The buttons of the phone set the volume, the player gives all it has.
    expect(phone.last.containsKey('volume'), isFalse);
    expect(phone.spotify.told, contains('volume $_own'));

    // It is in the list once.
    phone.ask('discover', {'on': true});
    expect(phone.listed, [
      'spotify:here',
      'spotify:den',
      'spotify:kitchen',
      'spotify:computer',
    ]);

    phone.play('A', next: ['B']);
    expect(phone.spotify.told.last, 'play $_own');
    expect(phone.last, containsPair('state', 2));

    // It ends with the page.
    phone.ask('disconnect');
    expect(phone.last, containsPair('connected', false));
    expect(phone.page.done.last, 'close');
    expect(phone.spotify.told.last, 'play $_own');
  });

  trial('knows a player that does not show its device by its name', (phone) {
    phone.ready(tells: false);
    phone.spotify.devices['computer'] = (_browser, 0.4);
    expect(phone.choose(), isNull);
    phone.play('A');
    expect(phone.spotify.told.last, 'play $_own');
  });

  trial('a page that cannot be loaded is closed again', (phone) {
    phone.page
      ..cookies.add(ConnectHere.pass)
      ..opened = (_) =>
          Timer(const Duration(seconds: 2), () => phone.page.tell(.failed));
    expect(
      phone.choose(const Duration(seconds: 5)),
      _says(SpotifyConnect.unreachable),
    );
    expect(phone.page.done.last, 'close');
    expect(phone.page.cookies, isNotEmpty);
  });

  trial('the sign-in of another account is forgotten', (phone) {
    phone.page.cookies.add(ConnectHere.pass);
    expect(phone.choose(), _says(SpotifyConnect.strange));
    expect(phone.page.done.last, 'forget');
    expect(phone.choose(), _says(SpotifyConnect.signIn));
  });

  trial('pauses when the headphones are unplugged', (phone) {
    phone.ready();
    phone.choose();
    phone.play('A');
    phone.page.tell(PageEvent.unplugged);
    phone.settle();
    expect(phone.spotify.told.last, 'pause $_own');
    expect(phone.last, containsPair('state', 3));
    expect(phone.page.done.last, 'mute false');
  });

  trial('a player that stopped is left', (phone) {
    phone.ready();
    phone.choose();
    phone.play('A');
    phone.page.tell(PageEvent.gone);
    phone.settle();
    expect(phone.last, containsPair('connected', false));
    expect(phone.connect.connected, isFalse);
  });

  trial('another speaker takes the place of the player', (phone) {
    phone.ready();
    phone.choose();
    phone.play('A');
    phone.ask('connect', {'deviceId': 'spotify:kitchen'});
    expect(phone.page.done.last, 'close');
    expect(phone.last, containsPair('deviceId', 'spotify:kitchen'));
    expect(phone.last['volume'], closeTo(0.5, 0.001));
  });

  trial('nobody hears an advertisement', (phone) {
    phone.ready();
    phone.choose();
    expect(phone.page.rules.blocked, contains('spotify.com/ad-logic/'));
    expect(phone.page.rules.sites, ['https://open.spotify.com']);
    phone.play('A', next: ['B']);
    phone.spotify.plays('spotify:ad:one', on: _own, length: 30000);
    phone.settle();
    expect(phone.page.done.last, 'mute true');
    // Unplugged during one, it stays silent.
    phone.page.tell(PageEvent.unplugged);
    phone.settle();
    expect(phone.page.done.last, 'mute true');
    phone.spotify.plays('spotify:track:B', on: _own);
    phone.settle();
    expect(phone.page.done.last, 'mute false');
  });

  trial('a speaker is silent during an advertisement', (phone) {
    List<double> volumes() => [
      for (final request in phone.spotify.asked)
        if (request.url.path.contains('/volume/'))
          ((jsonDecode(request.body) as Map<String, dynamic>)['volume']
                  as num) /
              ConnectSpeaker.loudest,
    ];
    void advert() {
      phone.spotify.plays('spotify:ad:one', length: 30000);
      phone.settle();
    }

    void song(String name) {
      phone.spotify.plays('spotify:track:$name');
      phone.settle();
    }

    phone.ask('connect', {'deviceId': 'spotify:kitchen'});
    phone.play('A', next: ['B', 'C']);
    song('A');
    advert();
    expect(volumes(), [0]);
    // It is not shown, and the listener can still set what comes after.
    phone.spotify.devices['kitchen'] = ('Kitchen', 0);
    phone.settle(const Duration(seconds: 3));
    phone.spotify.push();
    phone.settle();
    expect(phone.last['volume'], closeTo(0.5, 0.001));
    phone.ask('volume', {'volume': 0.25});
    expect(volumes(), [0]);
    song('B');
    expect(volumes().last, closeTo(0.25, 0.001));

    // One that is left in between gets its volume back.
    advert();
    expect(volumes().last, 0);
    phone.ask('disconnect');
    expect(volumes().last, closeTo(0.25, 0.001));
  });

  trial('a speaker does not stay silent for good', (phone) {
    phone.ask('connect', {'deviceId': 'spotify:kitchen'});
    phone.play('A');
    int count() =>
        phone.spotify.told.where((told) => told.startsWith('volume')).length;
    phone.spotify.plays('spotify:track:A');
    phone.settle();
    phone.spotify.plays('spotify:ad:one', length: 30000);
    phone.settle();
    expect(count(), 1);
    phone.settle(const Duration(seconds: 91));
    expect(count(), 2);
    phone.spotify.push();
    phone.settle();
    expect(count(), 2);
  });

  trial('waits for the end of an advertisement', (phone) {
    phone.ready();
    phone.choose();
    phone.play('A', next: ['B']);
    phone.settle(const Duration(seconds: 199));
    phone.spotify.plays('spotify:ad:one', on: _own, length: 30000);
    phone.settle(const Duration(seconds: 29));
    expect(phone.finishes, 0);
    expect(phone.last, containsPair('position', closeTo(199000, 1000)));

    // Some have the address of a song.
    phone.spotify.plays('spotify:track:Buy', on: _own, length: 30000, by: 'ad');
    phone.settle(const Duration(seconds: 29));
    expect(phone.finishes, 0);

    phone.spotify.plays('spotify:track:B', on: _own);
    phone.settle();
    expect(phone.finishes, 1);
  });

  trial('an advertisement before the first song takes its time', (phone) {
    phone.ready();
    phone.choose();
    phone.ask('load', {
      'token': ++phone.token,
      'song': (title: 'A', artist: '', isrc: '', seconds: 200, source: 'A'),
    });
    phone.ask('play');
    phone.spotify.plays('spotify:ad:one', on: _own, length: 30000);
    phone.settle(const Duration(seconds: 30));
    expect(phone.events.where((e) => e['failed'] == true), isEmpty);
    phone.spotify.plays('spotify:track:A', on: _own);
    phone.settle();
    expect(phone.last, containsPair('state', 2));
  });
}
