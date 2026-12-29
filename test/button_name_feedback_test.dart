import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/button_name_feedback.dart';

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
  late final _filter = ButtonNameMessenger(_recorder);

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
        if (call.method == 'SystemSound.play') sent.add('click');
        if (call.method == 'HapticFeedback.vibrate') {
          sent.add('${call.arguments ?? 'vibration'}'.split('.').last);
        }
        return null;
      },
    );
  });

  tearDown(() {
    ButtonNameFeedback.sound = true;
    ButtonNameFeedback.vibration = true;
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
            ListTile(title: const Text('Song'), onLongPress: () {}),
          ],
        ),
      ),
    ),
  );

  const iPhone = TargetPlatformVariant({TargetPlatform.iOS});
  const android = TargetPlatformVariant({TargetPlatform.android});

  for (final (sound, vibration, expected) in [
    (true, true, ['click', 'heavyImpact']),
    (false, true, ['heavyImpact']),
    (true, false, ['click']),
    (false, false, <String>[]),
  ]) {
    testWidgets('a held button on an iPhone with sound $sound and vibration '
        '$vibration', (tester) async {
      ButtonNameFeedback.sound = sound;
      ButtonNameFeedback.vibration = vibration;
      await pump(tester);
      await tester.longPress(find.byType(IconButton));
      await tester.pump();
      expect(find.text('Queue'), findsOneWidget);
      expect(sent, expected);
    }, variant: iPhone);
  }

  for (final (vibration, expected) in [
    (true, ['vibration']),
    (false, <String>[]),
  ]) {
    testWidgets('a held button on Android with vibration $vibration', (
      tester,
    ) async {
      ButtonNameFeedback.vibration = vibration;
      await pump(tester);
      await tester.longPress(find.byType(IconButton));
      await tester.pump();
      expect(find.text('Queue'), findsOneWidget);
      expect(sent, expected);
    }, variant: android);
  }

  testWidgets('other holds and vibrations stay as they are', (tester) async {
    ButtonNameFeedback.sound = false;
    ButtonNameFeedback.vibration = false;
    await pump(tester);
    await tester.longPress(find.text('Song'));
    await tester.pump();
    expect(sent, unorderedEquals(['click', 'heavyImpact']));

    sent.clear();
    await HapticFeedback.heavyImpact();
    await HapticFeedback.selectionClick();
    await SystemSound.play(SystemSoundType.click);
    expect(sent, ['heavyImpact', 'selectionClick', 'click']);
  }, variant: iPhone);

  test('both are on until they are turned off, and are kept', () {
    final fresh = AppSettings.fromJson({});
    expect(fresh.buttonNameSound, isTrue);
    expect(fresh.buttonNameVibration, isTrue);
    final off = AppSettings.fromJson(
      fresh
          .copyWith(buttonNameSound: false, buttonNameVibration: false)
          .toJson(),
    );
    expect(off.buttonNameSound, isFalse);
    expect(off.buttonNameVibration, isFalse);

    ButtonNameFeedback.follow(off);
    expect(ButtonNameFeedback.sound, isFalse);
    expect(ButtonNameFeedback.vibration, isFalse);
    ButtonNameFeedback.follow(fresh.copyWith(buttonNameSound: false));
    expect(ButtonNameFeedback.sound, isFalse);
    expect(ButtonNameFeedback.vibration, isTrue);
  });
}
