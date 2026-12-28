import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/cast_feed.dart';
import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/cast_playback_deck.dart';
import 'package:mornye/services/ffmpeg_models.dart';

FFmpegResult _result(bool success) =>
    FFmpegResult(success: success, returnCode: success ? 0 : 1, output: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a song is decoded from the asked position to the sender', () async {
    final commands = <List<String>>[];
    Future<FFmpegResult> execute(List<String> arguments) async {
      commands.add(arguments);
      return _result(true);
    }

    const url = 'http://192.0.2.2:4000/media/a.flac';
    await feedCast({
      'url': url,
      'address': 'tcp://127.0.0.1:4100',
      'position': 61250,
    }, execute: execute);
    await feedCast({
      'url': url,
      'address': 'tcp://127.0.0.1:4100',
      'position': 0,
    }, execute: execute);
    await feedCast({'url': url}, execute: execute);
    expect(commands, hasLength(2));
    final command = commands.first.join(' ');
    expect(command, contains('-ss 61.250 -i $url -map 0:a:0'));
    expect(command, endsWith('-ac 2 -f s16le tcp://127.0.0.1:4100'));
    expect(commands.last, isNot(contains('-ss')));
  });

  test('the sender hears of a song that cannot be opened', () async {
    final door = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final visit = door.first.then((visitor) => visitor.length);
    final wish = {
      'url': 'http://192.0.2.2:4000/media/a.flac',
      'address': 'tcp://127.0.0.1:${door.port}',
      'position': 0,
    };
    await feedCast(wish, execute: (_) async => _result(false));
    expect(await visit, 0);
    // One whose sender has gone on is no news.
    await door.close();
    await feedCast(wish, execute: (_) async => _result(false));
  });

  test('a receiver of sound gets songs of any format decoded', () async {
    const channel = MethodChannel('cast-feed-test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final events = StreamController<Object?>.broadcast(sync: true);
    final registered = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'state') return {'connected': false};
      if (call.method == 'register') {
        registered.add(call.arguments);
        return {'url': 'http://192.0.2.2:4000/media/1'};
      }
      return null;
    });
    final wishes = <Object?>[];
    final output = CastOutput(
      channel: channel,
      events: events.stream,
      feed: (wish) async => wishes.add(wish),
    );
    await output.initialize();
    final deck = CastPlaybackDeck(
      output: output,
      metadata: () => const MediaItem(id: 'song', title: 'A song'),
    );
    addTearDown(() async {
      await deck.dispose();
      output.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    void connect(String kind) => events.add({
      'connected': true,
      'deviceId': '$kind:den',
      'host': '192.0.2.10',
      'kind': kind,
    });

    connect('dlna');
    await expectLater(
      deck.setFileSource('/music/song.dsf'),
      throwsUnsupportedError,
    );
    connect('airplay');
    await deck.setFileSource('/music/song.dsf');
    expect(registered, [
      {'source': '/music/song.dsf', 'mime': 'audio/x-unknown'},
    ]);
    final wish = {'url': 'u', 'address': 'tcp://127.0.0.1:1', 'position': 0};
    events.add({'castFeed': wish});
    expect(wishes, [wish]);
    expect(output.connected, isTrue);
  });
}
