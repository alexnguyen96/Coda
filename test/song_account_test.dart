import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_account.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';

Extension _extension(String id) => Extension(
  id: id,
  name: id,
  displayName: id,
  version: '1',
  description: '',
  enabled: true,
  status: 'loaded',
  hasDownloadProvider: true,
  capabilities: const {'streaming': true},
);

final _song = PlayableMedia.streamedFromTrack(
  const Track(
    id: 'a',
    source: 'one',
    name: 'Song',
    artistName: 'Artist',
    albumName: 'Album',
    duration: 200,
  ),
);

class _Account implements SongAccount {
  final opened = <String>[];
  final cancelled = <String>[];
  SongStreamFailure? failure;
  Completer<void>? holds;

  @override
  String get id => 'account:example';
  @override
  String get name => 'Example Account';

  @override
  Future<SongStream> open(
    PlayableMedia media, {
    required String quality,
    required String requestId,
  }) async {
    opened.add(quality);
    await holds?.future;
    if (failure case final failure?) {
      throw SongStreamException(failure, message: 'No', provider: id);
    }
    return SongStream(
      url: Uri.parse('http://127.0.0.1:9/${opened.length}'),
      container: 'ogg',
      provider: id,
      providerName: name,
      quality: quality,
      playsOnly: true,
    );
  }

  @override
  Future<void> cancel(String requestId) async => cancelled.add(requestId);
}

void main() {
  late _Account account;
  late List<Map<String, dynamic>> asked;
  late List<String> cancelled;
  late SongStreamResolver resolver;
  var extensions = <Extension>[];
  var fallback = true;
  SongStreamChoice choice = (quality: 'high', provider: null);
  var now = DateTime(2026);
  Map<String, dynamic> reply = const {};

  setUp(() {
    account = _Account();
    asked = [];
    cancelled = [];
    extensions = [_extension('one'), _extension('two')];
    fallback = true;
    choice = (quality: 'high', provider: null);
    now = DateTime(2026);
    reply = {
      'success': true,
      'provider': 'one',
      'stream': {'url': 'https://media.example.invalid/a.m4a'},
      'attempts': [
        {'provider': 'two', 'reason': 'not_found'},
      ],
    };
    resolver =
        SongStreamResolver(
            ask: (fields, _) async {
              asked.add(fields);
              return reply;
            },
            cancel: (requestId) async => cancelled.add(requestId),
            isOffline: () async => false,
            isIOS: false,
            now: () => now,
          )
          ..accounts = (() => [account])
          ..choose = ((_) => choice)
          ..connect(
            () async => (
              settings: AppSettings(
                defaultService: 'one',
                autoFallback: fallback,
              ),
              extensions: ExtensionState(extensions: extensions),
            ),
          );
  });

  Future<SongStream> resolve() => resolver.resolve(_song, owner: 'player');
  List<String> providers(List<SongStreamAttempt> attempts) => [
    for (final attempt in attempts) attempt.provider,
  ];

  test('an account plays a song before any extension is asked', () async {
    final stream = await resolve();
    expect(stream.providerName, 'Example Account');
    expect(account.opened, ['high']);
    expect(asked, isEmpty);
    expect((await resolver.plan(_song)).providers, [
      'account:example',
      'one',
      'two',
    ]);
  });

  test('the extensions follow when the account does not have it', () async {
    account.failure = SongStreamFailure.notFound;
    final stream = await resolve();
    expect(stream.provider, 'one');
    expect(providers(stream.attempts), ['account:example', 'two']);
    expect(stream.attempts.first.failure, SongStreamFailure.notFound);
  });

  test('an account in trouble rests for a while', () async {
    account.failure = SongStreamFailure.rateLimited;
    await resolve();
    resolver.reject(await resolve());
    await resolve();
    expect(account.opened, hasLength(1));
    now = now.add(SongStreamResolver.cooldown * 2);
    resolver.reject(await resolve());
    await resolve();
    expect(account.opened.length, greaterThan(1));
  });

  test('when nothing has the song, every source is named', () async {
    account.failure = SongStreamFailure.signIn;
    reply = {
      'success': false,
      'error_type': 'not_found',
      'service': 'one',
      'attempts': [
        {'provider': 'one', 'reason': 'not_found'},
      ],
    };
    await expectLater(
      resolve(),
      throwsA(
        isA<SongStreamException>()
            .having((e) => e.failure, 'failure', SongStreamFailure.notFound)
            .having((e) => providers(e.attempts), 'attempts', [
              'account:example',
              'one',
            ]),
      ),
    );
  });

  test('an account is enough without extensions', () async {
    extensions = [];
    expect((await resolve()).provider, 'account:example');
    resolver.accounts = () => const [];
    await expectLater(
      resolver.plan(_song),
      throwsA(
        isA<SongStreamException>().having(
          (e) => e.failure,
          'failure',
          SongStreamFailure.noProvider,
        ),
      ),
    );
  });

  test('the source chosen for a song comes first', () async {
    choice = (quality: '', provider: 'two');
    final plan = await resolver.plan(_song);
    expect(plan.providers, ['two', 'one', 'account:example']);
    expect((await resolve()).provider, 'one');
    expect(account.opened, isEmpty);

    choice = (quality: '', provider: 'account:example');
    expect((await resolve()).provider, 'account:example');
  });

  test('without falling back only the first source is asked', () async {
    fallback = false;
    account.failure = SongStreamFailure.notFound;
    await expectLater(resolve(), throwsA(isA<SongStreamException>()));
    expect(asked, isEmpty);
    choice = (quality: '', provider: 'two');
    await resolve();
    expect(asked.single['service'], 'two');
    expect(account.opened, hasLength(1));
  });

  test('an address of an account is renewed there', () async {
    final stream = await resolve();
    final fresh = await resolver.renew(_song, stream);
    expect((fresh.provider, fresh.url.path), ('account:example', '/2'));
    expect(asked, isEmpty);
    expect((await resolve()).url, fresh.url);
  });

  test('a song nobody waits for is given up where it is asked for', () async {
    account.holds = Completer();
    final gone = expectLater(
      resolve(),
      throwsA(
        isA<SongStreamException>().having(
          (e) => e.failure,
          'failure',
          SongStreamFailure.cancelled,
        ),
      ),
    );
    await pumpEventQueue();
    resolver.release((owner, _) => owner == 'player');
    await gone;
    account
      ..failure = SongStreamFailure.cancelled
      ..holds!.complete();
    await pumpEventQueue();
    expect(account.cancelled, hasLength(1));
    expect(cancelled, isEmpty);
    expect(asked, isEmpty);
  });
}
