import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/player_visit.dart';
import 'package:mornye/services/player_page/web_player.dart';
import 'package:mornye/services/player_page/web_player_speakers.dart';
import 'package:mornye/services/song_speakers.dart';
import 'package:mornye/services/wanted_song.dart';

import 'support/fake_player_page.dart';

const _host = 'play.example.invalid';
const _here = 'page:example-a';

/// A phone with the web player of a service, and the page it runs in.
class _Phone {
  _Phone(this.async) {
    page
      ..answer = _run
      ..opened = (address) {
        final host = lands ?? address.host;
        page.tell(PageEvent.address, 'https://$host/');
        if (host == _host) state = {'ready': true, 'signed_in': signedIn};
      };
    speakers = WebPlayerSpeakers(
      page: page,
      now: () => async.getClock(DateTime(2026)).now(),
    )..events.listen(events.add);
    speakers.use([player('example-a')]);
  }

  final FakeAsync async;
  final page = FakePlayerPage();
  late final WebPlayerSpeakers speakers;
  final events = <Map<Object?, Object?>>[];
  final calls = <String>[];
  int token = 0;
  int looks = 0;

  bool signedIn = true;

  /// Where the page ends up in place of where it was sent.
  String? lands;

  /// What the page says; null while the script is not in it.
  Map<String, Object?>? state;

  Map<Object?, Object?> get last => events.last;
  int get finishes => events.where((e) => e['finished'] == true).length;

  WebPlayer player(String id) => WebPlayer(
    id: id,
    service: 'Example',
    name: 'This phone',
    about: 'Player',
    asks: 'Sign in',
    site: () async => WebPlayerSite(
      address: Uri.https(_host, '/'),
      signIn: Uri.https('accounts.example.invalid', '/'),
      rules: PageRules(account: id),
    ),
    find: (song) async {
      looks++;
      return song.title == 'Unknown' ? null : 'id-${song.title}';
    },
  );

  String? _run(String script) {
    final call = RegExp(
      r'JSON\.stringify\(window\.codaPlayer\.(\w+)\((.*)\)\) : ""$',
    ).firstMatch(script)!;
    final method = call[1]!, given = jsonDecode('[${call[2]}]') as List;
    if (state == null) return '';
    if (method != 'state') calls.add('$method ${given.join(' ')}'.trim());
    switch (method) {
      case 'open':
        state = {
          'ready': true,
          'signed_in': signedIn,
          'id': given.first,
          'waiting': true,
        };
      case 'pause':
        state!['playing'] = false;
      case 'play':
        state!['playing'] = true;
      case 'seek':
        state!['position_ms'] = given.first;
    }
    return jsonEncode(state);
  }

  void pass([Duration time = const Duration(milliseconds: 20)]) =>
      async.elapse(time);

  Object? ask(
    String method, [
    Map<String, Object?> given = const {},
    Duration time = const Duration(milliseconds: 20),
  ]) {
    Object? problem;
    unawaited(
      speakers
          .invoke(method, given)
          .then((_) {}, onError: (Object error) => problem = error),
    );
    pass(time);
    return problem;
  }

  Object? choose() =>
      ask('connect', const {'deviceId': _here}, const Duration(seconds: 40));

  Object? load(String name, {List<String> next = const []}) {
    WantedSong song(String name) =>
        (title: name, artist: 'Ann', isrc: '', seconds: 200, source: name);
    return ask('load', {
      'token': ++token,
      'song': song(name),
      'next': [for (final name in next) song(name)],
    });
  }

  /// The page starts what it was asked for.
  void starts([String? id]) {
    state = {
      'ready': true,
      'signed_in': signedIn,
      'id': id ?? state!['id'],
      'started': true,
      'playing': true,
      'position_ms': 0,
      'duration_ms': 200000,
    };
    pass(const Duration(seconds: 1));
  }

  void play(String name, {List<String> next = const []}) {
    expect(load(name, next: next), isNull);
    expect(ask('play'), isNull);
    starts();
  }
}

Matcher _says(String message) =>
    isA<PlatformException>().having((e) => e.message, 'message', message);

void main() {
  void trial(String what, void Function(_Phone phone) body) => test(
    what,
    () => fakeAsync((async) {
      final phone = _Phone(async);
      body(phone);
      phone.speakers.use(const []);
      async.elapse(const Duration(minutes: 1));
    }),
  );

  trial('each service is a row of its own', (phone) {
    phone.ask('discover', {'on': true});
    expect(phone.last['devices'], [
      {'id': _here, 'name': 'This phone', 'model': 'Player', 'kind': 'page'},
    ]);
    phone.page.offered = false;
    phone.ask('discover', {'on': true});
    expect(phone.last['devices'], isEmpty);
  });

  trial('plays a song and the next one without a gap', (phone) {
    expect(phone.choose(), isNull);
    expect(phone.last['deviceId'], _here);
    expect(phone.last['service'], 'Example');
    phone.play('One', next: ['Two']);
    expect(phone.calls, ['open id-One {position_ms: 0, next: id-Two}']);
    expect(phone.last['state'], 2);
    expect(phone.last['duration'], 200000);

    phone.starts('id-Two');
    expect(phone.finishes, 1);
    expect(phone.load('Two', next: ['Three']), isNull);
    expect(phone.ask('play'), isNull);
    expect(phone.calls.skip(1), ['next id-Three']);
    expect(phone.last['token'], 2);
    expect(phone.last['state'], 2);

    // The queue changed: the page is on a song nobody wants.
    phone.starts('id-Three');
    expect(phone.finishes, 2);
    phone.load('Other');
    phone.ask('play');
    expect(phone.calls.last, startsWith('open id-Other'));
    // What was found once is known.
    expect(phone.looks, 4);
  });

  trial('the last song ends', (phone) {
    phone
      ..choose()
      ..play('One');
    phone.state!.addAll({'ended': true, 'playing': false});
    phone.pass(const Duration(seconds: 2));
    expect(phone.finishes, 1);
    // Playing it again starts it anew.
    phone
      ..load('One')
      ..ask('play');
    expect(phone.calls.last, startsWith('open id-One'));
  });

  trial('pauses, goes on and moves in the song', (phone) {
    phone
      ..choose()
      ..load('One')
      ..ask('seek', {'position': 5000})
      ..ask('play');
    expect(phone.calls, ['open id-One {position_ms: 5000, next: }']);
    phone.starts();
    phone.ask('pause');
    phone.pass(const Duration(seconds: 6));
    expect(phone.last['state'], 3);
    phone.ask('seek', {'position': 90000});
    expect(phone.last['position'], 90000);
    phone.ask('play');
    expect(phone.last['state'], 2);
    expect(phone.calls.skip(1), ['pause', 'seek 90000', 'play']);
  });

  trial('a page that is still loading gets the song later', (phone) {
    phone
      ..choose()
      ..load('One');
    final before = phone.state;
    phone.state = null;
    expect(phone.ask('play'), isNull);
    expect(phone.calls, isEmpty);
    phone.state = before;
    phone.pass(const Duration(seconds: 1));
    expect(phone.calls, hasLength(1));

    // Paused while it loads, it does not start all the same.
    phone.state = null;
    expect(phone.ask('pause'), isNull);
    phone
      ..starts('id-One')
      ..pass(const Duration(seconds: 3));
    expect(phone.calls.last, 'pause');
    expect(phone.state!['playing'], isFalse);
  });

  trial('a song the service lacks gives way', (phone) {
    phone.choose();
    expect(phone.load('Unknown'), _says(SongSpeakers.notFound));
    phone
      ..load('One')
      ..ask('play');
    phone.state!['problem'] = 'unavailable';
    phone.pass(const Duration(seconds: 1));
    expect(phone.last['failed'], isTrue);
    expect(phone.last['reason'], isNull);

    // So does one that never starts.
    phone
      ..load('Two')
      ..ask('play')
      ..pass(const Duration(seconds: 26));
    expect(phone.last['failed'], isTrue);
    expect(phone.last['token'], 3);
  });

  trial('a song that is stuck is told of', (phone) {
    phone
      ..choose()
      ..play('One');
    phone.state!.addAll({'playing': false, 'waiting': true});
    phone.pass(const Duration(seconds: 20));
    expect(phone.last['state'], 2);
    phone.state!.addAll({'playing': true, 'waiting': false});
    phone.pass(const Duration(seconds: 2));
    phone.state!.addAll({
      'playing': false,
      'waiting': true,
      'position_ms': 60000,
    });
    phone.pass(const Duration(seconds: 20));
    expect(phone.last['failed'], isNull);
    phone.pass(const Duration(seconds: 8));
    expect(
      phone.events.singleWhere((e) => e['failed'] == true)['reason'],
      WebPlayerSpeakers.unreachable,
    );
    // Play tries again from there.
    phone.ask('play');
    expect(phone.calls.last, 'open id-One {position_ms: 60000, next: }');
  });

  trial('nobody hears an advertisement', (phone) {
    phone
      ..choose()
      ..load('One')
      ..ask('play');
    phone.state!.addAll({'advert': true, 'waiting': false, 'playing': true});
    phone.pass(const Duration(seconds: 40));
    expect(phone.page.done.last, 'mute true');
    expect(phone.events.where((e) => e['failed'] == true), isEmpty);
    phone.starts();
    expect(phone.page.done.last, 'mute false');
    expect(phone.last['state'], 2);
  });

  trial('a guest is asked to sign in once', (phone) {
    phone.signedIn = false;
    final problem = phone.choose();
    expect(problem, _says(WebPlayerSpeakers.signIn));
    expect(phone.page.done.last, 'close');
    final visit = (problem! as PlatformException).details as PlayerVisit;
    expect(visit.address.host, 'accounts.example.invalid');
    bool? done;
    phone.state = null;
    visit.done().then((value) => done = value);
    phone.pass();
    expect(done, isFalse);
    phone.state = {'ready': true, 'signed_in': true};
    visit.done().then((value) => done = value);
    phone.pass();
    expect(done, isTrue);

    visit.skip!();
    expect(phone.choose(), isNull);

    // The service wants to know after all.
    phone
      ..load('One')
      ..ask('play');
    phone.state!['problem'] = 'sign_in';
    phone.pass(const Duration(seconds: 1));
    expect(phone.last['reason'], WebPlayerSpeakers.signIn);
    phone.ask('disconnect');
    expect(phone.choose(), _says(WebPlayerSpeakers.signIn));
  });

  trial('a page that asks something first is shown', (phone) {
    phone.lands = 'consent.example.invalid';
    final problem = phone.choose();
    expect(problem, _says(WebPlayerSpeakers.signIn));
    final visit = (problem! as PlatformException).details as PlayerVisit;
    expect(visit.address.host, _host);
    expect(visit.skip, isNull);
  });

  trial('a page that does not load is told of', (phone) {
    phone.page.opened = (_) => phone.page.tell(PageEvent.failed);
    expect(phone.choose(), _says(WebPlayerSpeakers.unreachable));
    expect(phone.speakers.connected, isFalse);
    expect(
      phone.ask('connect', {'deviceId': 'page:gone'}),
      _says(WebPlayerSpeakers.unreachable),
    );
  });

  trial('headphones that are unplugged pause it', (phone) {
    phone
      ..choose()
      ..play('One');
    phone.page.tell(PageEvent.unplugged);
    phone.pass();
    expect(phone.calls.last, 'pause');
    expect(phone.page.done.last, 'mute false');
  });

  trial('ends with the page, the extension or on request', (phone) {
    void expectGone() {
      expect(phone.last['connected'], isFalse);
      expect(phone.speakers.connected, isFalse);
      expect(phone.page.done.last, 'close');
    }

    phone
      ..choose()
      ..play('One')
      ..page.tell(PageEvent.gone)
      ..pass();
    expectGone();
    phone
      ..choose()
      ..play('One');
    phone.state = null;
    phone.pass(const Duration(seconds: 30));
    expectGone();
    phone
      ..choose()
      ..ask('disconnect');
    expectGone();
    phone.choose();
    // Another version of the extension is as good.
    phone.speakers.use([phone.player('example-a')]);
    expect(phone.speakers.connected, isTrue);
    phone.speakers.use(const []);
    phone.pass();
    expectGone();
  });

  test('only a website the extension may use is a player', () {
    WebPlayerSite read(Object? answer) => WebPlayerSite.of(
      answer,
      account: 'example-a',
      hosts: const [_host, '*.example.org'],
    );
    final site = read({
      'address': 'https://$_host/',
      'sign_in': 'https://accounts.example.invalid/',
      'script': 'operate()',
      'blocked': ['ads.example.invalid/x', 7, '.*'],
    });
    expect(site.signIn!.host, 'accounts.example.invalid');
    expect(site.rules.account, 'example-a');
    expect(site.rules.sites, ['https://$_host']);
    expect(site.rules.script, endsWith('operate()'));
    expect(site.rules.blocked, containsAll(advertHosts));
    expect(site.rules.blocked.skip(advertHosts.length), [
      'ads.example.invalid/x',
    ]);
    expect(
      read({'address': 'https://a.example.org/', 'script': ''}).signIn,
      isNull,
    );
    for (final address in ['http://$_host/', 'https://example.org/', '']) {
      expect(
        () => read({'address': address, 'script': ''}),
        throwsFormatException,
      );
    }
    expect(() => read(null), throwsFormatException);
  });

  test('a damaged answer of the page is none', () {
    expect(WebPlayerState.of(null), isNull);
    expect(WebPlayerState.of('{'), isNull);
    expect(WebPlayerState.of('7'), isNull);
    final state = WebPlayerState.of('{"position_ms": -3, "id": null}')!;
    expect(state.position, Duration.zero);
    expect(state.id, isEmpty);
  });
}
