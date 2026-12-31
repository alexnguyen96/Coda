import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/app_state_database.dart';
import 'package:mornye/services/library_media_identity.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/utils/stream_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/music_player_automix_harness.dart'
    show AudioNative, FakeAutoMixAnalyzer;
import 'support/fake_song_gateway.dart';
import 'support/virtual_time.dart';

/// Keeps every saved queue; nothing reaches a database.
class _Sessions extends Fake implements AppStateDatabase {
  final saved = <String>[];

  @override
  Future<void> savePlaybackSession({
    required Uint8List mediaJson,
    required int index,
    required int positionMs,
    required bool shuffle,
    required String repeatMode,
  }) async => saved.add(String.fromCharCodes(mediaJson));

  @override
  Future<bool> updatePlaybackSessionState({
    required int index,
    required int positionMs,
    required bool shuffle,
    required String repeatMode,
  }) async => saved.isNotEmpty;

  @override
  Future<void> clearPlaybackSession() async {}

  @override
  Future<void> archivePlaybackSession(Map<String, dynamic> media) async {}
}

Track _track(String name) => Track(
  id: 'id/$name#1',
  source: 'fixture',
  name: name,
  artistName: 'Artist',
  albumName: 'Album',
  isrc: 'USABC1234567',
  trackNumber: 3,
  duration: 60,
);

PlayableMedia _song(String name) =>
    PlayableMedia.streamedFromTrack(_track(name));

PlayableMedia _file(String name) => PlayableMedia(
  id: name,
  source: '/music/$name.flac',
  title: name,
  artist: 'Artist',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late VirtualTime time;
  late AudioNative native;
  late FakeSongGateway gateway;
  late _Sessions sessions;
  late MusicPlayerRuntime runtime;
  late MusicPlayerHandler handler;
  late List<StreamFailure> failures;
  late Map<String, String> downloads;
  late List<PlayableMedia> library;

  setUp(() {
    library = const [];
    time = VirtualTime();
    autoMixStopwatch = time.stopwatch;
    addTearDown(() => autoMixStopwatch = Stopwatch.new);
    gateway = FakeSongGateway();
    sessions = _Sessions();
    downloads = {};
    failures = [];
    time.zone.run(() {
      native = AudioNative(time.stopwatch)..install();
      runtime = MusicPlayerRuntime(
        settings: const AppSettings(
          musicHaptics: false,
          autoplay: false,
          autoMix: false,
          gaplessPlayback: false,
        ),
        dependencies: PlaybackDependencies(
          streamGateway: gateway,
          sessionDatabase: sessions,
          songFile: (track, _) async => downloads[track.name],
        ),
      );
      runtime
        ..configure(runtime.settings)
        ..streamFailures.listen(failures.add);
      handler = MusicPlayerHandler(
        runtime: runtime,
        autoMixAnalyzer: FakeAutoMixAnalyzer(),
        autoplayLibraryLoader: (_) async => library,
      );
    });
  });

  tearDown(() async {
    await handler.dispose();
    await runtime.dispose();
  });

  Future<void> until(bool Function() ready, String reason) async {
    for (var i = 0; i < 1000; i++) {
      if (ready()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Playback did not reach $reason');
  }

  Future<void> settle() => Future<void>.delayed(const Duration(seconds: 2));
  String? source() => native.sources['music-player'];
  bool plays(String url) =>
      source() == url && native.playing.contains('music-player');
  String? title() => handler.mediaItem.value?.title;

  void playerTest(String description, Future<void> Function() body) =>
      test(description, () => time.run(body));

  playerTest(
    'a song plays from the address found, which is never saved',
    () async {
      final song = _song('One');
      await handler.setQueueAndPlay([song]);
      await until(() => plays(FakeSongGateway.address('One')), 'the stream');
      final item = handler.mediaItem.value!;
      expect(item.id, 'stream://track/fixture/id%2FOne%231');
      expect(item.extras!['source'], song.source);
      expect(SongStreamInfo.from(item.extras)!.providerName, 'Fixture');
      expect(item.extras!['bitrate'], 128);

      await settle();
      await handler.pause();
      await until(() => sessions.saved.isNotEmpty, 'a saved queue');
      for (final saved in sessions.saved) {
        expect(saved, contains(song.source));
        expect(saved, isNot(contains('127.0.0.1')));
        expect(saved, isNot(contains('media.example.invalid')));
      }
    },
  );

  playerTest('the stream of a song that is left ends', () async {
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(() => plays(FakeSongGateway.address('One')), 'the first song');
    await handler.skipToNext();
    await until(() => plays(FakeSongGateway.address('Two')), 'the second song');
    await until(
      () => gateway.closed.contains(FakeSongGateway.address('One')),
      'the end of the first stream',
    );
    expect(gateway.closed, isNot(contains(FakeSongGateway.address('Two'))));
  });

  playerTest('another source of a song goes on where it stands', () async {
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(
      () => plays(FakeSongGateway.address('One')),
      'the first source',
    );
    await handler.seek(const Duration(seconds: 20));
    await handler.reloadSong();
    await until(
      () => plays(FakeSongGateway.address('One', 2)),
      'the second source',
    );
    expect(title(), 'One');
    expect(
      handler.playbackState.value.position,
      greaterThanOrEqualTo(const Duration(seconds: 20)),
    );

    // A paused song only takes it once it plays again.
    await handler.pause();
    await handler.reloadSong();
    await settle();
    expect(native.playing, isNot(contains('music-player')));
    await handler.play();
    await until(
      () => plays(FakeSongGateway.address('One', 3)),
      'the third source',
    );
    expect(
      handler.playbackState.value.position,
      greaterThanOrEqualTo(const Duration(seconds: 20)),
    );
  });

  playerTest('the same song twice in a row opens twice', () async {
    await handler.setQueueAndPlay([_song('One'), _song('One')]);
    await until(() => plays(FakeSongGateway.address('One')), 'the first time');
    await handler.skipToNext();
    await until(
      () => plays(FakeSongGateway.address('One', 2)),
      'the second time',
    );
    await settle();
    expect(gateway.closed, contains(FakeSongGateway.address('One')));
    expect(gateway.closed, isNot(contains(FakeSongGateway.address('One', 2))));
  });

  playerTest('skipping while an address is looked for gives it up', () async {
    final gate = gateway.gates['One'] = Completer<void>();
    unawaited(handler.setQueueAndPlay([_song('One'), _song('Two')]));
    await until(() => gateway.opened.contains('One'), 'the first lookup');
    unawaited(handler.skipToNext());
    await until(() => gateway.kept.last == _song('Two').id, 'giving it up');
    gate.complete();
    await until(() => plays(FakeSongGateway.address('Two')), 'the second song');
    expect(native.resumedSources, [FakeSongGateway.address('Two')]);
    expect(failures, isEmpty);
    await until(
      () => gateway.closed.contains(FakeSongGateway.address('One')),
      'the end of the late stream',
    );
  });

  playerTest('a song no source has gives way to the next', () async {
    gateway.failures['One'] = SongStreamFailure.notFound;
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(() => plays(FakeSongGateway.address('Two')), 'the next song');
    expect(failures.single.song.title, 'One');
    expect(failures.single.error.failure, SongStreamFailure.notFound);
    expect(failures.single.skipped, isTrue);
  });

  for (final failure in [
    SongStreamFailure.offline,
    SongStreamFailure.noProvider,
    SongStreamFailure.signIn,
  ]) {
    playerTest('${failure.name} asks once, then plays the next file', () async {
      final songs = [for (var i = 0; i < 30; i++) _song('S$i')];
      for (final song in songs) {
        gateway.failures[song.title] = failure;
      }
      await handler.setQueueAndPlay([...songs, _file('Owned')]);
      await until(() => title() == 'Owned', 'the song with a file');
      expect(gateway.opened, ['S0']);
      expect(failures, hasLength(1));
    });

    playerTest('${failure.name} stops a queue without files', () async {
      final songs = [for (var i = 0; i < 30; i++) _song('S$i')];
      for (final song in songs) {
        gateway.failures[song.title] = failure;
      }
      await handler.setQueueAndPlay(songs);
      await until(() => failures.isNotEmpty, 'a reported failure');
      await settle();
      expect(gateway.opened, ['S0']);
      expect(failures.single.skipped, isFalse);
      expect(native.playing, isEmpty);
      expect(title(), 'S0');
    });
  }

  playerTest('a queue nobody has ends after a few tries', () async {
    final songs = [for (var i = 0; i < 40; i++) _song('S$i')];
    for (final song in songs) {
      gateway.failures[song.title] = SongStreamFailure.notFound;
    }
    await handler.setQueueAndPlay(songs);
    await until(
      () => failures.isNotEmpty && !failures.last.skipped,
      'the end of the tries',
    );
    await settle();
    expect(gateway.opened.length, lessThanOrEqualTo(11));
    expect(native.playing, isEmpty);
  });

  playerTest('an address the engine cannot play is looked for again', () async {
    native.sourceFailures.add(FakeSongGateway.address('One'));
    await handler.setQueueAndPlay([_song('One')]);
    await until(
      () => plays(FakeSongGateway.address('One', 2)),
      'another address',
    );
    expect(gateway.rejected, [FakeSongGateway.address('One')]);
    expect(failures, isEmpty);
  });

  playerTest('a song that keeps failing gives way after one retry', () async {
    native.sourceFailures.addAll([
      FakeSongGateway.address('One'),
      FakeSongGateway.address('One', 2),
    ]);
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(() => plays(FakeSongGateway.address('Two')), 'the next song');
    expect(gateway.opened.where((title) => title == 'One'), hasLength(2));
  });

  playerTest('the next two songs are found once the first plays', () async {
    await handler.setQueueAndPlay([
      for (final name in ['One', 'Two', 'Three', 'Four']) _song(name),
    ]);
    await until(() => plays(FakeSongGateway.address('One')), 'the first song');
    expect(gateway.ahead.where((songs) => songs.isNotEmpty), isEmpty);
    // The engine's progress is what tells that it has played for a while.
    for (var second = 1; second < 20; second++) {
      native.positions['music-player'] = second * 1000;
      await Future<void>.delayed(const Duration(seconds: 1));
      if (gateway.ahead.any((songs) => songs.isNotEmpty)) break;
    }
    expect(gateway.ahead.last, ['Two', 'Three']);
    expect(gateway.opened, ['One']);
  });

  test('a restart keeps streamed songs and what they are', () async {
    final song = _song('One');
    final restored = await prepareRestoredPlaybackMedia(
      [song.toJson()],
      loadLibraryCoverPath: (_) async => null,
      fileExists: (_) async => false,
    );
    final media = restored.items.single;
    expect(media.source, song.source);
    expect(media.isStreamed, isTrue);
    expect(media.catalogTrack!.id, 'id/One#1');
    expect(media.catalogTrack!.source, 'fixture');
    expect(media.displayMetadata['isrc'], 'USABC1234567');
  });

  test('a song is loved as its row is, and marks that row', () {
    final track = _track('One');
    final item = PlayableMedia.streamedFromTrack(track).toMediaItem();
    final loved = collectionTrackForMedia(item, null);
    expect(loved.id, track.id);
    expect(loved.source, 'fixture');
    expect(loved.isrc, track.isrc);

    final identity = CurrentTrackIdentity.of(
      mediaId: item.id,
      catalog: catalogTrackKey(catalogTrackOf(item)!),
    );
    expect(identity.isrc, 'USABC1234567');
    expect(identity.matchKey, isNotEmpty);
  });

  test('ids of any form survive in the name of a song', () {
    for (final (extension, id) in [
      ('fixture', 'a/b:c#track02?x=1&y=%20'),
      ('', 'catalog:123'),
      ('fixture.audio', '日本語 é'),
    ]) {
      final source = streamSource(extensionId: extension, trackId: id);
      expect(source, isNot(contains('#')));
      expect(parseStreamSource(source), (extensionId: extension, trackId: id));
    }
    expect(parseStreamSource('stream://track/fixture/'), isNull);
    expect(parseStreamSource('https://example.invalid/a'), isNull);
  });

  playerTest('a downloaded copy plays in place of the stream', () async {
    final folder = Directory.systemTemp.createTempSync('song-stream-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/one.flac')..writeAsBytesSync([1]);
    downloads['One'] = file.path;
    await handler.setQueueAndPlay([_song('One'), _song('Two')]);
    await until(() => plays(file.path), 'the file');
    expect(gateway.opened, isEmpty);
    final extras = handler.mediaItem.value!.extras!;
    expect(extras['source'], file.path);
    expect(extras['originSource'], _song('One').source);

    // Deleted since, the song streams again under its own name.
    file.deleteSync();
    downloads.clear();
    await handler.skipToNext();
    await until(() => plays(FakeSongGateway.address('Two')), 'the second song');
    await handler.skipToQueueItem(0);
    await until(() => plays(FakeSongGateway.address('One')), 'the stream');
    expect(handler.mediaItem.value!.extras!['source'], _song('One').source);
    expect(handler.mediaItem.value!.extras!['originSource'], isNull);
  });

  group('Autoplay', () {
    setUp(() {
      library = [_file('Owned')];
      runtime.configure(runtime.settings.copyWith(autoplay: true));
    });

    List<String> queued() => [
      for (final item in handler.queue.value) item.title,
    ];

    playerTest('goes on online after a song that streams', () async {
      final asked = <String>[];
      runtime.similarSongs = (song) async {
        asked.add(song.title);
        return [_song('Similar')];
      };
      await handler.setQueueAndPlay([_song('One')]);
      await until(() => queued().length > 1, 'a next song');
      expect(asked, ['One']);
      expect(queued(), ['One', 'Similar']);
      await handler.skipToNext();
      await until(
        () => plays(FakeSongGateway.address('Similar')),
        'the next song',
      );
    });

    for (final (name, similar) in [
      ('none is found', (PlayableMedia _) async => <PlayableMedia>[]),
      (
        'the search fails',
        (PlayableMedia _) async => throw const SocketException('offline'),
      ),
    ]) {
      playerTest('goes on with the Library when $name', () async {
        runtime.similarSongs = similar;
        await handler.setQueueAndPlay([_song('One')]);
        await until(() => queued().length > 1, 'a next song');
        expect(queued(), ['One', 'Owned']);
      });
    }

    playerTest('stays in the Library after a file', () async {
      final folder = Directory.systemTemp.createTempSync('song-autoplay-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File('${folder.path}/file.flac')..writeAsBytesSync([1]);
      runtime.similarSongs = (_) async => [_song('Similar')];
      await handler.setQueueAndPlay([
        PlayableMedia(id: 'file', source: file.path, title: 'File', artist: ''),
      ]);
      await until(() => queued().length > 1, 'a next song');
      expect(queued(), ['File', 'Owned']);
    });
  });
}
