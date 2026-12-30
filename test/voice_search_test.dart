import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/services/voice_search.dart';
import 'package:mornye/widgets/coda/coda_search_field.dart';
import 'package:mornye/widgets/voice_search_sheet.dart';

import 'support/coda_app.dart';

const _channel = MethodChannel('com.zarz.mornye/voice_search');

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// The phone's half: [answer] ends the listening.
class _Phone {
  _Phone() {
    _messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'listen':
          prompt = (call.arguments as Map<Object?, Object?>)['prompt'];
          return (answer = Completer<String?>()).future;
        case 'stop':
          answer.complete(heard);
        case 'cancel':
          answer.complete(null);
      }
      return null;
    });
  }

  final calls = <String>[];
  Object? prompt;
  String? heard;
  late Completer<String?> answer;

  /// iPhone: the words so far.
  Future<void> hears(String words) {
    heard = words;
    return _messenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('heard', words)),
      (_) {},
    );
  }
}

class _Player extends Fake implements MusicPlayerController {
  final toggles = <bool>[];

  @override
  Future<void> togglePlayPause(bool isPlaying) async => toggles.add(isPlaying);
}

void main() {
  setUpCoda();
  late _Phone phone;
  late _Player player;

  setUp(() {
    phone = _Phone();
    player = _Player();
  });
  tearDown(() => _messenger.setMockMethodCallHandler(_channel, null));

  Future<List<String?>> pumpButton(
    WidgetTester tester, {
    bool playing = false,
  }) async {
    final answers = <String?>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          musicPlayerControllerProvider.overrideWithValue(player),
          playbackPlayingProvider.overrideWithValue(playing),
          activeRemotePlaybackProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () async =>
                    answers.add(await searchByVoice(context, ref)),
                child: const Text('Speak'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Speak'));
    await tester.pumpAndSettle();
    return answers;
  }

  testWidgets('Android listens in its own window', (tester) async {
    final answers = await pumpButton(tester, playing: true);
    expect(phone.prompt, 'Say a song, artist or album');
    // Nothing of the app is over it, and the phone quiets the music itself.
    expect(find.text('Say a song, artist or album'), findsNothing);
    phone.answer.complete(' blue in green ');
    await tester.pumpAndSettle();
    expect(answers, ['blue in green']);
    expect(player.toggles, isEmpty);
  });

  testWidgets('a phone that cannot listen says why', (tester) async {
    for (final (code, text) in [
      ('unavailable', 'This device has no speech recognition'),
      ('permission', 'Allow the microphone'),
      ('failed', "Search by voice couldn't start"),
    ]) {
      final answers = await pumpButton(tester);
      phone.answer.completeError(PlatformException(code: code));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining(text), findsOneWidget);
      expect(answers, [null]);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('iPhone shows the words as they come, and the music waits', (
    tester,
  ) async {
    final answers = await pumpButton(tester, playing: true);
    expect(player.toggles, [true]);
    expect(find.text('Say a song, artist or album'), findsOneWidget);
    await phone.hears('blue');
    await tester.pump();
    expect(find.text('blue'), findsOneWidget);
    await phone.hears('blue in green');
    await tester.pump();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(answers, ['blue in green']);
    expect(player.toggles, [true, false]);
    expect(phone.calls, ['listen', 'stop']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('closing the sheet turns the microphone off', (tester) async {
    final answers = await pumpButton(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(phone.calls, ['listen', 'cancel']);
    expect(answers, [null]);
    expect(find.text('Nothing was heard'), findsNothing);
    expect(player.toggles, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('silence says that nothing was heard', (tester) async {
    final answers = await pumpButton(tester);
    phone.answer.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Nothing was heard'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(answers, [null]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('a build without it has no speech recognition', () async {
    _messenger.setMockMethodCallHandler(_channel, null);
    await expectLater(
      const VoiceSearch().listen(prompt: ''),
      throwsA(
        isA<VoiceSearchException>().having(
          (error) => error.error,
          'error',
          VoiceSearchError.unavailable,
        ),
      ),
    );
  });

  testWidgets('the words land in the field and are searched for', (
    tester,
  ) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.search);
    await settleCoda(tester, 60);
    await tester.tap(find.byTooltip('Search by voice'));
    await settleCoda(tester, 10);
    phone.answer.complete('blue in green');
    await settleCoda(tester, 60);
    final field = tester.widget<CodaSearchField>(find.byType(CodaSearchField));
    expect(field.controller.text, 'blue in green');
    // The cross takes the microphone's place.
    expect(find.byTooltip('Search by voice'), findsNothing);
    await tester.tap(find.byTooltip('Clear'));
    await settleCoda(tester, 30);
    expect(find.text('blue in green'), findsOneWidget);
    expect(find.byTooltip('Search by voice'), findsOneWidget);
  });
}
