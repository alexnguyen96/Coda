import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_lyrics_account.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Map<String, dynamic>> given;
  late bool wanted;
  Object pass = '';
  late SpotifyLyricsAccount account;

  setUp(() {
    given = [];
    wanted = true;
    pass = (access: 'one', badge: 'badge');
    account = SpotifyLyricsAccount(
      wanted: () => wanted,
      talk: <T>(Future<T> Function(SpotifyLibraryClient client) use) async =>
          pass is ServiceException ? throw pass : pass as T,
      run: (request) async => given.add(request),
    );
  });

  test('a sign-in is handed over once, and again when it is renewed', () async {
    await account.ready();
    await account.ready();
    expect(given, [
      {
        'operation': 'account_songs_lyrics',
        'service': 'spotify',
        'access': 'one',
        'badge': 'badge',
      },
    ]);
    pass = (access: 'two', badge: 'badge');
    await Future.wait([account.ready(), account.ready()]);
    expect(given.map((request) => request['access']), ['one', 'two']);
  });

  test('it is taken back with the account or the source', () async {
    await account.ready();
    pass = const ServiceException(ServiceProblem.offline);
    await account.ready();
    expect(given, hasLength(1));
    pass = const ServiceException(ServiceProblem.signedOut);
    await account.ready();
    expect(given.map((request) => request['access']), ['one', '']);
    pass = (access: 'two', badge: '');
    await account.ready();
    wanted = false;
    await account.ready();
    expect(given.map((request) => request['access']), ['one', '', 'two', '']);
  });

  test('a source nobody turned on asks for nothing', () async {
    wanted = false;
    await account.ready();
    expect(given, isEmpty);
  });

  test('every search online waits for it, reading a file does not', () async {
    const channel = MethodChannel('com.zarz.mornye/backend');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'getLyricsLRC' ? '' : '{}';
    });
    PlatformBridge.beforeLyricsSearch = () async => calls.add('ready');
    addTearDown(() {
      PlatformBridge.beforeLyricsSearch = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await PlatformBridge.getLyricsLRC('', 'Song', 'Ann', filePath: '/song.mp3');
    expect(calls, ['getLyricsLRC']);
    calls.clear();
    await PlatformBridge.getLyricsLRC('', 'Song', 'Ann');
    await PlatformBridge.getLyricsLRCWithSource('', 'Song', 'Ann');
    await PlatformBridge.getLyricsFromProvider(
      'spotify_account',
      trackName: 'Song',
      artistName: 'Ann',
    );
    expect(calls, [
      'ready',
      'getLyricsLRC',
      'ready',
      'getLyricsLRCWithSource',
      'ready',
      'getLyricsFromProvider',
    ]);
  });
}
