import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/handover_provider.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/handover/handover_seal.dart';
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/lastfm/lastfm_key_store.dart';
import 'package:mornye/services/lastfm/lastfm_store.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_api.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_service.dart';
import 'package:mornye/services/music_player_runtime.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One phone: its own player and connections over the mocked secure storage,
/// which [_nextPhone] empties.
ProviderContainer _phone() {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      musicPlayerRuntimeProvider.overrideWithValue(MusicPlayerRuntime()),
      handoverNetworkStorageProvider.overrideWithValue(NetworkStorageService()),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void _nextPhone() {
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory folder;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('handover_accounts');
    messenger.setMockMethodCallHandler(paths, (_) async => folder.path);
    _nextPhone();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(paths, null);
    folder.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> sent(ProviderContainer container) async =>
      jsonDecode(jsonEncode(await exportHandoverAccounts(container.read)))
          as Map<String, dynamic>;

  test('every sign-in moves to the other phone', () async {
    final old = _phone();
    final store = old.read(serviceAccountStoreProvider);
    await store.writeAccount(LibraryService.spotify, (
      user: 'listener',
      session: {'refresh': 'token-a'},
    ));
    // Signed in on a page that stays on this phone.
    await store.writeAccount(LibraryService.youtubeMusic, (
      user: 'listener',
      session: {},
    ));
    await store.writeSpotifyApp('app-of-mine');
    await store.writePending({'state': 'under way'});
    await const LastfmKeyStore().write(
      const LastfmCredentials(apiKey: 'my-key', apiSecret: 'my-secret'),
    );
    final lastfm = LocalLastfmStore();
    await lastfm.writeSession(
      const LastfmSession(username: 'listener', key: 'session'),
    );
    await lastfm.write(enabled: true, nowPlaying: false, queue: []);
    final brainz = localListenBrainzStore();
    await brainz.writeSession(
      const ListenBrainzAccount(username: 'listener', token: 'token-b'),
    );
    await brainz.write(enabled: false, nowPlaying: true, queue: []);
    await old
        .read(handoverNetworkStorageProvider)
        .save(
          const NetworkConnection(
            id: 'one',
            name: 'Shelf',
            protocol: NetworkProtocol.webdav,
            address: 'https://example.invalid/music',
            username: 'listener',
            password: 'secret',
          ),
        );
    await old.read(lyricsAiKeyStoreProvider).write('openai', 'key-a');
    await old.read(lyricsAiKeyStoreProvider).write('genius', 'key-b');

    final accounts = await sent(old);
    expect(jsonEncode(accounts), isNot(contains('under way')));
    final listed = handoverAccountNames(accounts);
    expect(listed.names, ['Spotify', 'Last.fm', 'ListenBrainz', 'Shelf']);
    expect(listed.keys, 2);

    _nextPhone();
    final next = _phone();
    // Its player and Library were already looked at, signed out.
    final runtime = next.read(musicPlayerRuntimeProvider);
    await runtime.lastfm.initialize();
    expect(runtime.lastfm.connected, isFalse);
    next.listen(serviceLibraryProvider(LibraryService.spotify), (_, _) {});
    await next
        .read(serviceLibraryProvider(LibraryService.spotify).notifier)
        .whenRead();
    expect(await next.read(lyricsAiKeyProvider('openai').future), '');

    expect(
      await importHandoverAccounts(next.read, next.invalidate, accounts),
      isTrue,
    );

    await next
        .read(serviceLibraryProvider(LibraryService.spotify).notifier)
        .whenRead();
    expect(
      next.read(serviceLibraryProvider(LibraryService.spotify)).user,
      'listener',
    );
    final there = next.read(serviceAccountStoreProvider);
    expect((await there.readAccount(LibraryService.spotify))?.session, {
      'refresh': 'token-a',
    });
    expect(await there.readSpotifyApp(), 'app-of-mine');
    expect(await there.readAccount(LibraryService.appleMusic), isNull);

    expect(runtime.lastfm.username, 'listener');
    expect(runtime.lastfm.ownKeys, isTrue);
    expect(runtime.lastfm.apiKey, 'my-key');
    expect(runtime.lastfm.enabled, isTrue);
    expect(runtime.lastfm.nowPlaying, isFalse);
    expect((await LocalLastfmStore().readSession())?.key, 'session');
    expect(runtime.librefm.connected, isFalse);
    expect(runtime.listenBrainz.username, 'listener');
    expect(runtime.listenBrainz.enabled, isFalse);
    expect((await localListenBrainzStore().readSession())?.token, 'token-b');

    final connections = await next
        .read(handoverNetworkStorageProvider)
        .connections();
    expect(connections.single.password, 'secret');
    expect(await next.read(lyricsAiKeyProvider('openai').future), 'key-a');
    expect(await next.read(lyricsAiKeyProvider('genius').future), 'key-b');
  });

  test('one sign-in that does not work leaves the others', () async {
    final next = _phone();
    expect(
      await importHandoverAccounts(next.read, next.invalidate, {
        'lastfm': {'session': 'odd'},
        'listenbrainz': {
          'session': {'name': 'listener', 'token': 'token-b'},
        },
        'connections': [
          {'id': 'broken'},
          'odd',
        ],
        'keys': {'openai': 'key-a', 'unknown': 'key-c', 'gemini': 4},
      }),
      isFalse,
    );
    final runtime = next.read(musicPlayerRuntimeProvider);
    expect(runtime.lastfm.connected, isFalse);
    expect(runtime.listenBrainz.username, 'listener');
    expect(await next.read(lyricsAiKeyProvider('openai').future), 'key-a');
    // Only keys Coda knows are written.
    expect(await next.read(lyricsAiKeyStoreProvider).read('unknown'), isNull);
  });

  test('a phone without sign-ins hands on none', () async {
    final accounts = await sent(_phone());
    final listed = handoverAccountNames(accounts);
    expect(listed.names, isEmpty);
    expect(listed.keys, 0);
    final next = _phone();
    expect(
      await importHandoverAccounts(next.read, next.invalidate, accounts),
      isTrue,
    );
  });

  test('sealing asks the backend with keys as text', () async {
    const link = MethodChannel('com.zarz.mornye/link');
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(link, (call) async {
      calls.add((call.method, jsonDecode(call.arguments as String)));
      // 32 bytes, as the backend writes them: without padding.
      final key = base64Url.encode(List.filled(32, 255)).replaceAll('=', '');
      return call.method == 'linkHandoverKeys'
          ? jsonEncode({'private': key, 'public': key})
          : 'null';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(link, null));
    const seal = ChannelHandoverSeal();
    final keys = await seal.keys();
    expect(keys.public, List.filled(32, 255));
    await seal.seal(
      public: keys.public,
      token: Uint8List(32),
      input: '/in',
      output: '/out',
    );
    await seal.open(
      private: keys.private,
      token: Uint8List(32),
      input: '/in',
      output: '/out',
    );
    final (method, arguments) = calls[1];
    expect(method, 'linkHandoverSeal');
    expect(arguments, {
      'public': '${'_' * 42}8',
      'token': 'A' * 43,
      'input': '/in',
      'output': '/out',
    });
    expect(calls[2].$1, 'linkHandoverOpen');
  });
}
