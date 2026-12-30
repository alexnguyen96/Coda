import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/app_backup_provider.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/handover_provider.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/settings/backup_restore_page.dart';
import 'package:mornye/services/auto_backup.dart';
import 'package:mornye/services/backup_service.dart';
import 'package:mornye/services/code_scanner.dart';
import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_receiver.dart';
import 'package:mornye/services/handover/handover_sender.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/link/link_pairing_qr.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixed_settings.dart';
import 'support/pump_frames.dart';

final _code = HandoverCode(
  publicKey: Uint8List(32),
  token: Uint8List(32),
  port: 40123,
  hosts: ['192.168.1.20'],
);

class _Settings extends FixedSettingsNotifier {
  @override
  Future<void> restoreFromBackup(Map<String, dynamic> json) async =>
      state = state.copyWith(locale: AppSettings.fromJson(json).locale);
}

class _Status extends AutoBackupStatusNotifier {
  @override
  AutoBackupStatus build() => const AutoBackupStatus();
}

class _Extensions extends ExtensionNotifier {
  @override
  ExtensionState build() => const ExtensionState();
}

class _Keys implements LyricsAiKeyStore {
  final kept = <String, String>{};

  @override
  Future<String?> read(String provider) async => kept[provider];

  @override
  Future<void> write(String provider, String key) async => kept[provider] = key;

  @override
  Future<void> delete(String provider) async => kept.remove(provider);
}

class _Scanner extends CodeScanner {
  const _Scanner(this.text);

  final String? text;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String?> scan({required String hint, required String close}) async =>
      text;
}

class _Receiver extends HandoverReceiver {
  _Receiver({this.failure});

  final Object? failure;
  final _done = Completer<HandoverBundle?>();
  final _amount = ValueNotifier<double?>(null);
  bool _shut = false;

  @override
  ValueListenable<double?> get progress => _amount;

  @override
  Future<HandoverBundle?> get received => _done.future;

  @override
  Future<HandoverCode> open() async {
    if (failure case final failure?) throw failure;
    return _code;
  }

  @override
  Future<void> close() async {
    _shut = true;
    if (!_done.isCompleted) _done.complete(null);
  }
}

class _Sender extends HandoverSender {
  final _looks = Completer<Uri>();

  @override
  Future<Uri> find(HandoverCode code) => _looks.future;
}

void main() {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory folder;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDesktopPlatformOverride = false;
    folder = Directory.systemTemp.createTempSync('handover_flow');
    messenger.setMockMethodCallHandler(paths, (_) async => folder.path);
  });
  tearDown(() {
    debugDesktopPlatformOverride = null;
    messenger.setMockMethodCallHandler(paths, null);
    folder.deleteSync(recursive: true);
  });

  Future<ProviderContainer> open(
    WidgetTester tester, {
    HandoverReceiver Function()? receiver,
    HandoverSender? sender,
    String? scans,
    _Keys? keys,
    bool mornye = true,
  }) async {
    tester.view.physicalSize = const Size(400, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        settingsProvider.overrideWith(_Settings.new),
        extensionProvider.overrideWith(_Extensions.new),
        autoBackupStatusProvider.overrideWith(_Status.new),
        codeScannerProvider.overrideWithValue(_Scanner(scans)),
        if (keys != null) lyricsAiKeyStoreProvider.overrideWithValue(keys),
        if (receiver != null)
          handoverReceiverProvider.overrideWithValue(receiver),
        if (sender != null) handoverSenderProvider.overrideWithValue(sender),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.light(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const BackupRestorePage(),
        ),
      ),
    );
    await pumpFrames(tester);
    return container;
  }

  for (final mornye in [true, false]) {
    testWidgets('a phone shows a code and restores what the other one sends '
        '(${mornye ? 'Mornye' : 'Material'})', (tester) async {
      final receiver = _Receiver();
      final keys = _Keys();
      final container = await open(
        tester,
        receiver: () => receiver,
        keys: keys,
        mornye: mornye,
      );
      await tester.tap(find.text('Receive from another phone'));
      await pumpFrames(tester);
      final shown = tester.widget<LinkPairingQr>(find.byType(LinkPairingQr));
      expect(HandoverCode.parse(shown.text)?.port, 40123);
      expect(
        find.textContaining('choose “Send to another phone”'),
        findsOneWidget,
      );

      receiver._amount.value = 0.5;
      await pumpFrames(tester, 3);
      expect(find.byType(LinkPairingQr), findsNothing);
      expect(find.text('Receiving…'), findsOneWidget);

      final backup = File('${folder.path}/backup')
        ..writeAsStringSync(
          jsonEncode({
            'magic': BackupService.magic,
            'data': {'settings': const AppSettings(locale: 'de').toJson()},
          }),
        );
      receiver._done.complete(
        HandoverBundle(
          accounts: {
            'keys': {'openai': 'key-a'},
            'services': {
              'spotify': {'user': 'listener', 'session': 'odd'},
            },
          },
          backup: backup,
        ),
      );
      // Reading the backup leaves the fake clock.
      for (var i = 0; i < 40; i++) {
        if (find.textContaining('Sign-ins:').evaluate().isNotEmpty) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await pumpFrames(tester, 2);
      }
      await pumpFrames(tester);
      expect(find.text('App settings').hitTestable(), findsWidgets);
      expect(find.text('Sign-ins: Spotify'), findsOneWidget);
      expect(find.text('1 key for another service'), findsOneWidget);
      expect(keys.kept, isEmpty);

      await tester.tap(find.text('Restore').last);
      await pumpFrames(tester);
      expect(container.read(settingsProvider).locale, 'de');
      expect(keys.kept, {'openai': 'key-a'});
      expect(receiver._shut, isTrue);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('a code that ran out can be had anew', (tester) async {
    final receivers = [_Receiver(), _Receiver()];
    var next = 0;
    await open(tester, receiver: () => receivers[next++]);
    await tester.tap(find.text('Receive from another phone'));
    await pumpFrames(tester);
    receivers[0]._done.complete(null);
    await pumpFrames(tester);
    expect(find.byType(LinkPairingQr), findsNothing);
    expect(find.textContaining('The code has expired'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await pumpFrames(tester);
    expect(find.byType(LinkPairingQr), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await pumpFrames(tester);
    expect(receivers[1]._shut, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a phone on no network says so', (tester) async {
    await open(
      tester,
      receiver: () => _Receiver(failure: const HandoverOfflineException()),
    );
    await tester.tap(find.text('Receive from another phone'));
    await pumpFrames(tester);
    expect(find.textContaining('Connect this phone to Wi-Fi'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'sending asks first and tells when the other phone is out of reach',
    (tester) async {
      final sender = _Sender();
      await open(tester, sender: sender, scans: _code.text);
      await tester.tap(find.text('Send to another phone'));
      await pumpFrames(tester);
      expect(find.text('Send everything to this phone?'), findsOneWidget);
      expect(find.text('Looking for the other phone…'), findsNothing);
      await tester.tap(find.text('Send'));
      await pumpFrames(tester);
      expect(find.text('Looking for the other phone…'), findsOneWidget);
      sender._looks.completeError(
        const HandoverException(HandoverProblem.notFound),
      );
      await pumpFrames(tester);
      expect(find.text('Looking for the other phone…'), findsNothing);
      expect(
        find.textContaining('The other phone could not be reached'),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('sending can be called off', (tester) async {
    final sender = _Sender();
    await open(tester, sender: sender, scans: _code.text);
    await tester.tap(find.text('Send to another phone'));
    await pumpFrames(tester);
    await tester.tap(find.text('Send'));
    await pumpFrames(tester);
    await tester.tap(find.text('Cancel'));
    await pumpFrames(tester);
    expect(find.text('Looking for the other phone…'), findsNothing);
    // Nothing is collected once the phone turns up.
    sender._looks.complete(_code.at('192.168.1.20'));
    await pumpFrames(tester);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('another code is told from the right one', (tester) async {
    await open(tester, scans: 'https://example.invalid/');
    await tester.tap(find.text('Send to another phone'));
    await pumpFrames(tester);
    expect(find.textContaining('This is another kind of code'), findsOneWidget);
    expect(find.text('Send everything to this phone?'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
