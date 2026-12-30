import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';

Extension extension(String id) => Extension(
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

PlayableMedia song(String id) => PlayableMedia.streamedFromTrack(
  Track(
    id: id,
    source: 'one',
    name: 'Song $id',
    artistName: 'Artist',
    albumName: 'Album',
    duration: 200,
  ),
);

/// A question to the backend, answered by the test.
class Question {
  Question(this.fields, this.requestId);

  final Map<String, dynamic> fields;
  final String requestId;
  final reply = Completer<Map<String, dynamic>>();

  void find(
    String url, {
    String provider = 'one',
    DateTime? expires,
    String quality = 'best',
    List<Map<String, String>> attempts = const [],
  }) => reply.complete({
    'success': true,
    'provider': provider,
    'provider_name': 'Fixture $provider',
    'track_id': 'x',
    'quality': quality,
    'stream': {
      'url': url,
      'container': 'm4a',
      'expires_at': ?expires?.millisecondsSinceEpoch,
    },
    'attempts': attempts,
  });

  void fail(String type, {String provider = 'one', String error = ''}) =>
      reply.complete({
        'success': false,
        'error': error,
        'error_type': type,
        'service': provider,
        'attempts': [
          {'provider': provider, 'reason': type},
        ],
      });
}

void main() {
  late SongStreamResolver resolver;
  late List<Question> questions;
  late List<String> cancelled;
  late DateTime now;
  var offline = false;
  var extensions = [extension('one'), extension('two')];
  var settings = const AppSettings(defaultService: 'one', autoFallback: true);
  const player = 'player';

  setUp(() {
    questions = [];
    cancelled = [];
    now = DateTime(2026, 1, 1, 12);
    offline = false;
    extensions = [extension('one'), extension('two')];
    settings = const AppSettings(defaultService: 'one', autoFallback: true);
    resolver =
        SongStreamResolver(
          ask: (fields, requestId) {
            final question = Question(fields, requestId);
            questions.add(question);
            return question.reply.future;
          },
          cancel: (requestId) async => cancelled.add(requestId),
          isOffline: () async => offline,
          isIOS: false,
          now: () => now,
        )..connect(
          () async => (
            settings: settings,
            extensions: ExtensionState(extensions: extensions),
          ),
        );
  });

  Future<Object> outcome(Future<SongStream> stream) => stream.then<Object>(
    (stream) => '${stream.url}',
    onError: (Object error) => error,
  );
  Matcher failsWith(SongStreamFailure failure) =>
      isA<SongStreamException>().having((e) => e.failure, 'failure', failure);

  test('a second ask joins the first, and a kept answer serves both', () async {
    final first = resolver.resolve(song('a'), owner: player);
    final second = resolver.resolve(song('a'), owner: 'other');
    await pumpEventQueue();
    expect(questions, hasLength(1));
    expect(questions.single.fields['track_name'], 'Song a');
    expect(questions.single.fields['stream_containers'], contains('webm'));
    questions.single.find('https://media.example.invalid/a');
    final stream = await first;
    expect(stream.url.path, '/a');
    expect(stream.providerName, 'Fixture one');
    expect(identical(await second, stream), isTrue);
    expect(
      identical(await resolver.resolve(song('a'), owner: player), stream),
      isTrue,
    );
    expect(questions, hasLength(1));
  });

  test('an answer is kept until its expiry, or twenty minutes', () async {
    Future<void> ask(DateTime? expires) async {
      final answer = resolver.resolve(song('a'), owner: player);
      await pumpEventQueue();
      if (!questions.last.reply.isCompleted) {
        questions.last.find(
          'https://media.example.invalid/a',
          expires: expires,
        );
      }
      await answer;
    }

    await ask(now.add(const Duration(minutes: 10)));
    now = now.add(const Duration(minutes: 8, seconds: 59));
    await ask(null);
    expect(questions, hasLength(1));
    now = now.add(const Duration(seconds: 1));
    await ask(null);
    expect(questions, hasLength(2));
    now = now.add(const Duration(minutes: 19, seconds: 59));
    await ask(null);
    expect(questions, hasLength(2));
    now = now.add(const Duration(seconds: 1));
    await ask(null);
    expect(questions, hasLength(3));
  });

  test('a refresh takes no kept answer and says so', () async {
    var answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    questions.last.find('https://media.example.invalid/a');
    await answer;
    expect(questions.last.fields, isNot(contains('stream_force_refresh')));
    answer = resolver.resolve(song('a'), owner: player, refresh: true);
    await pumpEventQueue();
    expect(questions.last.fields['stream_force_refresh'], true);
    questions.last.find('https://media.example.invalid/b');
    expect((await answer).url.path, '/b');
  });

  test('a refused address is renewed from the same source', () async {
    final answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    questions.last.find(
      'https://media.example.invalid/a',
      provider: 'two',
      quality: 'aac',
    );
    final stream = await answer;
    final renewed = resolver.renew(song('a'), stream);
    await pumpEventQueue();
    final fields = questions.last.fields;
    expect(fields['service'], 'two');
    expect(fields['use_fallback'], false);
    expect(fields['quality'], 'aac');
    expect(fields['stream_force_refresh'], true);
    questions.last.find('https://media.example.invalid/b', provider: 'two');
    final fresh = await renewed;
    expect(fresh.url.path, '/b');
    // The next play starts at the new address.
    expect(
      identical(await resolver.resolve(song('a'), owner: player), fresh),
      isTrue,
    );
    expect(questions, hasLength(2));
  });

  test('a skipped song is cancelled once nobody waits for it', () async {
    final playing = outcome(resolver.resolve(song('a'), owner: player));
    final other = outcome(resolver.resolve(song('a'), owner: 'other'));
    await pumpEventQueue();
    resolver.release((owner, _) => owner == player);
    expect(cancelled, isEmpty);
    resolver.release((owner, _) => owner == 'other');
    expect(cancelled, [questions.single.requestId]);
    expect(await playing, failsWith(SongStreamFailure.cancelled));
    expect(await other, failsWith(SongStreamFailure.cancelled));
    // A late answer is dropped, and the song can be asked for again.
    questions.single.find('https://media.example.invalid/late');
    final again = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    expect(questions, hasLength(2));
    questions.last.find('https://media.example.invalid/a');
    expect((await again).url.path, '/a');
  });

  test('a song given up before it is asked for is never asked for', () async {
    final playing = outcome(resolver.resolve(song('a'), owner: player));
    resolver.release((_, media) => media.id == song('a').id);
    expect(await playing, failsWith(SongStreamFailure.cancelled));
    expect(questions, isEmpty);
  });

  test('failures are typed', () async {
    for (final (type, error, expected) in [
      ('no_stream_provider', '', SongStreamFailure.noProvider),
      ('verification_required', '', SongStreamFailure.verification),
      ('provider_reauth_required', '', SongStreamFailure.signIn),
      ('rate_limited', '', SongStreamFailure.rateLimited),
      ('not_found', '', SongStreamFailure.notFound),
      ('cancelled', '', SongStreamFailure.cancelled),
      ('extension_error', 'HTTP 429', SongStreamFailure.rateLimited),
      ('extension_error', 'Please log in first', SongStreamFailure.signIn),
      ('extension_error', 'Something broke', SongStreamFailure.other),
      ('network', 'timeout', SongStreamFailure.other),
    ]) {
      final id = '$type $error';
      final answer = outcome(resolver.resolve(song(id), owner: player));
      await pumpEventQueue();
      questions.last.fail(type, error: error);
      expect(await answer, failsWith(expected), reason: id);
      now = now.add(const Duration(minutes: 5));
    }
    offline = true;
    final answer = outcome(resolver.resolve(song('off'), owner: player));
    await pumpEventQueue();
    questions.last.fail('network');
    expect(await answer, failsWith(SongStreamFailure.offline));
  });

  test('without an extension or an open app nothing is asked', () async {
    extensions = [];
    expect(
      await outcome(resolver.resolve(song('a'), owner: player)),
      failsWith(SongStreamFailure.noProvider),
    );
    final disconnect = resolver.connect(() async => throw StateError('gone'));
    disconnect();
    expect(
      await outcome(resolver.resolve(song('a'), owner: player)),
      failsWith(SongStreamFailure.other),
    );
    expect(questions, isEmpty);
  });

  test('a backend without the call asks to open the app', () async {
    final answer = outcome(resolver.resolve(song('a'), owner: player));
    await pumpEventQueue();
    questions.single.reply.completeError(MissingPluginException());
    final error = await answer;
    expect(error, failsWith(SongStreamFailure.other));
    expect('$error', contains('Open the app'));
  });

  test('a source that failed rests for a minute', () async {
    var answer = outcome(resolver.resolve(song('a'), owner: player));
    await pumpEventQueue();
    // Falling back worked, but the first source said why it did not.
    questions.last.find(
      'https://media.example.invalid/a',
      provider: 'two',
      attempts: [
        {'provider': 'one', 'reason': 'rate_limited'},
      ],
    );
    await answer;
    answer = outcome(resolver.resolve(song('b'), owner: player));
    await pumpEventQueue();
    expect(questions.last.fields['service'], 'two');
    expect(questions.last.fields['duration_retry_exclude'], ['one']);
    questions.last.find('https://media.example.invalid/b', provider: 'two');
    await answer;
    now = now.add(const Duration(seconds: 60));
    answer = outcome(resolver.resolve(song('c'), owner: player));
    await pumpEventQueue();
    expect(questions.last.fields['service'], 'one');
    questions.last.fail('not_found');
    await answer;
    // Not having one song says nothing of the source.
    answer = outcome(resolver.resolve(song('d'), owner: player));
    await pumpEventQueue();
    expect(questions.last.fields['service'], 'one');
    questions.last.find('https://media.example.invalid/d');
    await answer;
  });

  test('a rejected address is looked up afresh, elsewhere first', () async {
    var answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    questions.last.find('https://media.example.invalid/a');
    resolver.reject(await answer);
    answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    expect(questions, hasLength(2));
    expect(questions.last.fields['service'], 'two');
    expect(questions.last.fields['stream_force_refresh'], true);
    questions.last.find('https://media.example.invalid/b', provider: 'two');
    expect((await answer).url.path, '/b');
    await resolver.resolve(song('a'), owner: player);
    expect(questions, hasLength(2));
  });

  test('the quality and extension of a song can be chosen', () async {
    resolver.choose = (media) =>
        (quality: media.title == 'Song a' ? 'small' : '', provider: 'two');
    unawaited(outcome(resolver.resolve(song('a'), owner: player)));
    unawaited(outcome(resolver.resolve(song('b'), owner: player)));
    await pumpEventQueue();
    expect(questions.map((q) => q.fields['quality']), ['small', '']);
    expect(questions.map((q) => q.fields['service']), ['two', 'two']);
  });

  test('an answer is not kept across a change of settings', () async {
    var answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    questions.last.find('https://media.example.invalid/a');
    await answer;
    settings = const AppSettings(defaultService: 'two', autoFallback: true);
    answer = resolver.resolve(song('a'), owner: player);
    await pumpEventQueue();
    expect(questions, hasLength(2));
    questions.last.find('https://media.example.invalid/b');
    await answer;
  });

  group('ahead of time', () {
    test('the next songs are found once and play from the answer', () async {
      resolver.prepare([song('a'), song('b')]);
      await pumpEventQueue();
      resolver.prepare([song('a'), song('b')]);
      await pumpEventQueue();
      expect(questions.map((q) => q.fields['track_name']), [
        'Song a',
        'Song b',
      ]);
      final joined = resolver.resolve(song('a'), owner: player);
      await pumpEventQueue();
      questions[0].find('https://media.example.invalid/a');
      questions[1].find('https://media.example.invalid/b');
      expect((await joined).url.path, '/a');
      await pumpEventQueue();
      expect((await resolver.resolve(song('b'), owner: player)).url.path, '/b');
      expect(questions, hasLength(2));
    });

    test('a song no longer next is given up unless it plays', () async {
      resolver.prepare([song('a'), song('b')]);
      await pumpEventQueue();
      unawaited(outcome(resolver.resolve(song('b'), owner: player)));
      await pumpEventQueue();
      resolver.prepare([song('c')]);
      await pumpEventQueue();
      expect(cancelled, [questions[0].requestId]);
      expect(questions.last.fields['track_name'], 'Song c');
      resolver.prepare(const []);
      expect(cancelled, [questions[0].requestId, questions[2].requestId]);
    });

    test('nothing is asked while every source rests', () async {
      extensions = [extension('one')];
      final answer = outcome(resolver.resolve(song('a'), owner: player));
      await pumpEventQueue();
      questions.last.fail('rate_limited');
      expect(await answer, failsWith(SongStreamFailure.rateLimited));
      resolver.prepare([song('b')]);
      await pumpEventQueue();
      expect(questions, hasLength(1));
      // Playing it asks all the same.
      unawaited(outcome(resolver.resolve(song('b'), owner: player)));
      await pumpEventQueue();
      expect(questions, hasLength(2));
    });
  });
}
