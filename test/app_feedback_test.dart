import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/app_feedback.dart';

/// Puts the app's filter between the widgets and the recorded messages.
class _Binding extends AutomatedTestWidgetsFlutterBinding {
  static final _Binding instance = _Binding();

  @override
  TestDefaultBinaryMessenger createBinaryMessenger() =>
      _Filtered(super.createBinaryMessenger());
}

class _Filtered extends TestDefaultBinaryMessenger {
  _Filtered(this._recorder) : super(_recorder.delegate);

  final TestDefaultBinaryMessenger _recorder;
  late final _filter = AppFeedbackMessenger(_recorder);

  @override
  Future<ByteData?>? send(String channel, ByteData? message) =>
      _filter.send(channel, message);

  @override
  void setMockMessageHandler(
    String channel,
    MessageHandler? handler, [
    Object? identity,
  ]) => _recorder.setMockMessageHandler(channel, handler, identity);
}

void main() {
  final binding = _Binding.instance;
  final sent = <String>[];

  setUp(() {
    sent.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        final kind = '${call.arguments ?? 'plain'}'.split('.').last;
        switch (call.method) {
          case 'SystemSound.play':
            sent.add('sound $kind');
          case 'HapticFeedback.vibrate':
            sent.add('haptic $kind');
          case 'Clipboard.setData':
            final text = (call.arguments as Map)['text'] as String;
            sent.add('copied ${text.length}');
        }
        return null;
      },
    );
  });

  tearDown(() {
    AppFeedback.sounds = true;
    AppFeedback.haptics = true;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            IconButton(
              tooltip: 'Queue',
              onPressed: () {},
              icon: const Icon(Icons.list),
            ),
            ListTile(
              title: const Text('Song'),
              onTap: () {},
              onLongPress: () {},
            ),
          ],
        ),
      ),
    ),
  );

  /// A held button, a held row, a tapped row and what the app itself asks for.
  Future<void> touchAll(WidgetTester tester) async {
    await pump(tester);
    await tester.longPress(find.byType(IconButton));
    await tester.pump();
    expect(find.text('Queue'), findsOneWidget);
    await tester.longPress(find.text('Song'));
    await tester.tap(find.text('Song'));
    await tester.pump(const Duration(seconds: 2));
    await HapticFeedback.selectionClick();
    await HapticFeedback.mediumImpact();
    await SystemSound.play(SystemSoundType.tick);
    await tester.pumpAndSettle();
  }

  const phones = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  });

  for (final (sounds, haptics) in [
    (true, true),
    (false, true),
    (true, false),
    (false, false),
  ]) {
    testWidgets('sounds $sounds and haptics $haptics hold for the whole app', (
      tester,
    ) async {
      AppFeedback.sounds = sounds;
      AppFeedback.haptics = haptics;
      await touchAll(tester);
      final iPhone = defaultTargetPlatform == TargetPlatform.iOS;
      expect(sent.where((what) => what.startsWith('sound')), [
        if (sounds) ...[
          // An iPhone clicks for both holds, Android for the tap.
          if (iPhone) 'sound click',
          'sound click',
          'sound tick',
        ],
      ]);
      expect(sent.where((what) => what.startsWith('haptic')), [
        if (haptics) ...[
          iPhone ? 'haptic heavyImpact' : 'haptic plain',
          iPhone ? 'haptic heavyImpact' : 'haptic plain',
          'haptic selectionClick',
          'haptic mediumImpact',
        ],
      ]);
    }, variant: phones);
  }

  test('everything else still reaches the phone', () async {
    AppFeedback.sounds = false;
    AppFeedback.haptics = false;
    final long = 'a' * 500;
    await Clipboard.setData(const ClipboardData(text: 'short'));
    await Clipboard.setData(ClipboardData(text: long));
    expect(sent, ['copied 5', 'copied 500']);
  });

  test('both are on until they are turned off, and are kept', () {
    final fresh = AppSettings.fromJson({});
    expect(fresh.feedbackSounds, isTrue);
    expect(fresh.feedbackHaptics, isTrue);
    final off = AppSettings.fromJson(
      fresh.copyWith(feedbackSounds: false, feedbackHaptics: false).toJson(),
    );
    expect(off.feedbackSounds, isFalse);
    expect(off.feedbackHaptics, isFalse);

    AppFeedback.follow(off);
    expect((AppFeedback.sounds, AppFeedback.haptics), (false, false));
    AppFeedback.follow(fresh.copyWith(feedbackSounds: false));
    expect((AppFeedback.sounds, AppFeedback.haptics), (false, true));
  });
}
