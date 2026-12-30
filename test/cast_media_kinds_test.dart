import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/cast_playback_deck.dart';
import 'package:mornye/services/media_kind.dart';
import 'package:mornye/services/playback_deck.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';

/// A receiver that is given the names of songs.
class _ByName implements CastTransport {
  // ignore: close_sinks, the test closes it.
  final sent = StreamController<Object?>.broadcast(sync: true);
  final loads = <Map<String, Object?>>[];
  bool missing = false;

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (method != 'load') return null;
    if (missing) {
      throw PlatformException(
        code: 'CAST_UNAVAILABLE',
        message: SpotifyConnect.notFound,
      );
    }
    loads.add(arguments!);
    return null;
  }

  @override
  Stream<Object?> events() => sent.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cast-kinds-test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late CastOutput output;
  late StreamController<Object?> events;
  late List<MethodCall> calls;
  late List<Map<Object?, Object?>> registered;
  Map<Object?, Object?>? load;
  MediaItem? item;
  final decks = <CastPlaybackDeck>[];

  setUp(() async {
    events = StreamController<Object?>.broadcast(sync: true);
    calls = [];
    registered = [];
    load = null;
    item = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'state':
          return {'connected': false};
        case 'register':
          registered.add(call.arguments as Map<Object?, Object?>);
          return {'url': 'http://192.0.2.2:4000/media/${registered.length}'};
        case 'load':
          load = call.arguments as Map<Object?, Object?>;
      }
      return null;
    });
    output = CastOutput(channel: channel, events: events.stream);
    await output.initialize();
    events.add({'connected': true, 'deviceId': 'tv', 'host': '192.0.2.10'});
    calls.clear();
  });
  tearDown(() async {
    for (final deck in decks) {
      await deck.dispose();
    }
    decks.clear();
    output.dispose();
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  CastPlaybackDeck deck() {
    final created = CastPlaybackDeck(output: output, metadata: () => item);
    decks.add(created);
    return created;
  }

  test('a station is refused before anything reaches the receiver', () async {
    item = const MediaItem(
      id: 'radio:custom:0123456789abcdef',
      title: 'Night Station',
      isLive: true,
      extras: {
        'source': 'https://example.com/stream.mp3',
        'kind': 'radio',
        'collectionId': 'radio:custom:0123456789abcdef',
      },
    );
    final cast = deck();
    await expectLater(
      cast.setNetworkSource('https://example.com/stream.mp3'),
      throwsA(
        isA<CastUnsupportedMedia>().having(
          (error) => error.kind,
          'kind',
          MediaKind.radio,
        ),
      ),
    );
    expect(calls, isEmpty);
    expect(cast.state, PlaybackDeckState.stopped);
    expect(
      const CastUnsupportedMedia(MediaKind.radio).toString(),
      'CastUnsupportedMedia(radio)',
    );
  });

  test('an episode URL casts as a buffered file through the server', () async {
    item = const MediaItem(
      id: 'episode:0123456789abcdef:fedcba9876543210',
      title: 'Episode One',
      artist: 'A Show',
      album: 'A Show',
      duration: Duration(minutes: 40),
      extras: {
        'source': 'https://cdn.example.com/feeds/episode-one.mp3?id=7',
        'kind': 'episode',
        'collectionId': 'podcast:0123456789abcdef',
      },
    );
    await deck().setNetworkSource(
      'https://cdn.example.com/feeds/episode-one.mp3?id=7',
    );
    expect(registered.first, {
      'source': 'https://cdn.example.com/feeds/episode-one.mp3?id=7',
      'mime': 'audio/mpeg',
    });
    expect(load!['mime'], 'audio/mpeg');
    expect(load!['title'], 'Episode One');
    expect(load!['duration'], 2400000);
  });

  test('a receiver with its own way to songs gets no podcast', () async {
    final speaker = _ByName();
    output.dispose();
    output = CastOutput(transport: speaker, nativePicker: false);
    await output.initialize();
    speaker.sent.add({'connected': true, 'deviceId': 'den', 'kind': 'spotify'});
    item = const MediaItem(
      id: 'episode:0123456789abcdef:fedcba9876543210',
      title: 'Episode One',
      extras: {
        'source': 'https://cdn.example.com/feeds/episode-one.mp3',
        'kind': 'episode',
        'collectionId': 'podcast:0123456789abcdef',
      },
    );
    await expectLater(
      deck().setNetworkSource('https://cdn.example.com/feeds/episode-one.mp3'),
      throwsA(isA<CastUnsupportedMedia>()),
    );
    expect(speaker.loads, isEmpty);

    // The songs behind the one that plays go along up to the next podcast.
    const song = MediaItem(
      id: 'one',
      title: 'One',
      artist: 'Artist',
      extras: {
        'source': '/music/one.flac',
        'displayMetadata': {'isrc': 'QZAAA2600001'},
      },
    );
    final podcast = item!;
    item = song;
    final cast = deck()
      ..upcoming = () => [
        const MediaItem(id: 'two', title: 'Two', artist: 'Artist'),
        podcast,
        song,
      ];
    await cast.setFileSource('/music/one.flac');
    expect(cast.state, PlaybackDeckState.paused);
    final loaded = speaker.loads.single;
    expect(loaded['song'], (
      title: 'One',
      artist: 'Artist',
      isrc: 'QZAAA2600001',
      seconds: 0,
      source: '/music/one.flac',
    ));
    expect(
      [for (final next in loaded['next']! as List<WantedSong>) next.title],
      ['Two'],
    );

    speaker.missing = true;
    await expectLater(
      cast.setFileSource('/music/one.flac'),
      throwsA(
        isA<CastSongRefused>().having(
          (error) => error.format,
          'format',
          'Spotify Connect',
        ),
      ),
    );
    await cast.dispose();
    decks.clear();
    await speaker.sent.close();
  });

  test('an audiobook file in m4b casts as MP4 audio', () async {
    item = const MediaItem(
      id: 'book:0123456789abcdef:0',
      title: 'Chapter One',
      artist: 'An Author',
      album: 'A Book',
      extras: {
        'source': '/books/A Book/a.book.m4b',
        'kind': 'book',
        'collectionId': 'book:0123456789abcdef',
      },
    );
    await deck().setFileSource('/books/A Book/a.book.m4b');
    expect(registered.first['mime'], 'audio/mp4');
    expect(load!['mime'], 'audio/mp4');
  });

  test('a dot in a folder name is no file extension', () async {
    item = const MediaItem(id: 'song', title: 'A song');
    await expectLater(
      deck().setFileSource('/music/v1.5/track'),
      throwsA(isA<UnsupportedError>()),
    );
    expect(registered, isEmpty);
  });
}
