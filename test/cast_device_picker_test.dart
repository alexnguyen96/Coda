import 'dart:async';

import 'package:flutter/services.dart'
    show MethodChannel, PlatformException, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/web_player_speakers.dart';
import 'package:mornye/services/spotify_connect/connect_here.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/cast_device_picker.dart';
import 'package:mornye/widgets/desktop/desktop_push_button.dart';

/// A sender whose `connect` reports a session of the chosen device's kind.
class _FakeSender implements CastTransport {
  final calls = <(String, Map<String, Object?>?)>[];
  final sent = StreamController<Object?>.broadcast(sync: true);
  final kinds = <String, String>{};

  /// Why the next `connect` fails.
  String? refusal;
  Object? details;

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    calls.add((method, arguments));
    switch (method) {
      case 'state':
        return {'connected': false};
      case 'connect':
        if (refusal case final message?) {
          refusal = null;
          throw PlatformException(
            code: 'SPOTIFY_CONNECT',
            message: message,
            details: details,
          );
        }
        final id = arguments!['deviceId']! as String;
        sent.add({
          'connected': true,
          'deviceId': id,
          'deviceName': 'Receiver $id',
          'host': '192.0.2.30',
          'kind': kinds[id],
        });
      case 'disconnect':
        sent.add({'connected': false});
    }
    return null;
  }

  @override
  Stream<Object?> events() => sent.stream;

  void devices(List<Map<String, Object?>> list) {
    for (final device in list) {
      kinds[device['id']! as String] = '${device['kind'] ?? 'cast'}';
    }
    sent.add({'devices': list});
  }
}

const _receivers = [
  {'id': 'tv-1', 'name': 'Living Room', 'model': 'Stick'},
  {
    'id': 'dlna:uuid-1',
    'name': 'Kitchen',
    'model': 'Speaker One',
    'kind': 'dlna',
  },
  {'id': 'fcast:den', 'name': 'Den', 'kind': 'fcast'},
  {'id': 'bluos:192.0.2.30:11000', 'name': 'NODE', 'kind': 'bluos'},
  {'id': 'next:1', 'name': 'Attic', 'kind': 'a-future-protocol'},
];

void main() {
  late _FakeSender sender;
  late CastOutput output;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    sender = _FakeSender();
    output = CastOutput(transport: sender, nativePicker: false);
  });
  tearDown(() async {
    output.dispose();
    await sender.sent.close();
  });

  Future<void> open(
    WidgetTester tester, {
    required bool mornye,
    Set<CastKind>? kinds,
  }) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Mornye's glass reads the settings.
    final container = ProviderContainer(
      overrides: [
        initialSettingsProvider.overrideWithValue(const AppSettings()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: mornye
              ? MornyeTheme.build(Brightness.dark, accent: MornyeAccent.blue)
              : AppTheme.light(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showCastDevicePicker(
                    context,
                    output: output,
                    kinds: kinds,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    // The first frames of a sheet count as short ones, however late they are.
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Map<String, Object?>? lastCall(String method) =>
      sender.calls.lastWhere((call) => call.$1 == method).$2;

  testWidgets('this phone asks for its sign-in, then plays', (tester) async {
    var signedIn = false;
    final messenger = tester.binding.defaultBinaryMessenger;
    const page = MethodChannel(PlayerPage.channelName);
    messenger
      ..setMockMethodCallHandler(
        page,
        (call) async => call.method == 'hasCookie' ? signedIn : null,
      )
      ..setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async => null,
      );
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(page, null)
        ..setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    await open(tester, mornye: false);
    sender
      ..refusal = SpotifyConnect.signIn
      ..details = ConnectHere(
        name: 'This phone',
        about: '',
        asks: 'Sign in',
      ).visit
      ..devices([
        {
          'id': SpotifyConnect.here,
          'name': 'This phone',
          'model': "Spotify's own player",
          'kind': 'spotify',
        },
      ]);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.smartphone), findsOneWidget);
    await tester.tap(find.text('This phone'));
    await tester.pumpAndSettle();
    expect(find.text('accounts.spotify.com'), findsOneWidget);

    signedIn = true;
    PlayerPage.instance.hear(PageEvent.address, 'https://open.spotify.com/');
    await tester.pumpAndSettle();
    expect(output.deviceId, SpotifyConnect.here);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('This phone'), findsNothing);
  });

  testWidgets('the player of a service names it', (tester) async {
    await open(tester, mornye: false);
    sender.devices([
      {
        'id': 'page:example-a',
        'name': 'This phone',
        'model': "Example's own player",
        'kind': 'page',
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.smartphone), findsOneWidget);
    expect(find.text("Example's own player"), findsOneWidget);
    sender.refusal = WebPlayerSpeakers.unreachable;
    await tester.tap(find.text('This phone'));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not answer'), findsOneWidget);
    await tester.tap(find.text('This phone'));
    await tester.pumpAndSettle();
    expect(output.kind, CastKind.page);
  });

  for (final mornye in [false, true]) {
    final style = mornye ? 'Mornye' : 'Material';

    testWidgets('$style lists every kind, connects and stops', (tester) async {
      await open(tester, mornye: mornye);
      expect(find.text('Cast to TV'), findsOneWidget);
      expect(
        find.text(
          'Google Cast, AirPlay, DLNA, FCast and BluOS devices on the same Wi-Fi network',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Looking for Google Cast, AirPlay, DLNA, FCast and BluOS devices…',
        ),
        findsOneWidget,
      );
      expect(lastCall('discover'), {'on': true});

      sender.devices(_receivers);
      // The sheet animates from the searching row to the new list height.
      await tester.pumpAndSettle();
      expect(find.text('Living Room'), findsOneWidget);
      expect(find.text('Google Cast · Stick'), findsOneWidget);
      expect(find.text('DLNA · Speaker One'), findsOneWidget);
      expect(find.text('FCast'), findsOneWidget);
      expect(find.text('BluOS'), findsOneWidget);
      // A kind this build does not know is listed without a protocol name.
      expect(find.text('Attic'), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-device-searching')), findsNothing);
      expect(find.byKey(const ValueKey('cast-stop')), findsNothing);

      await tester.tap(find.text('Kitchen'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      if (!mornye) {
        // A phone shows the receiver checked before the sheet closes.
        expect(
          tester
              .widget<AppSheetOption>(
                find.widgetWithText(AppSheetOption, 'Kitchen'),
              )
              .selected,
          isTrue,
        );
      }
      await tester.pumpAndSettle();
      expect(lastCall('connect'), {'deviceId': 'dlna:uuid-1'});
      expect(output.connected, isTrue);
      expect(output.kind, CastKind.dlna);
      // Closing the sheet stops looking.
      expect(sender.calls.last.$1, 'discover');
      expect(sender.calls.last.$2, {'on': false});
      expect(find.text('Kitchen'), findsNothing);

      await tester.tap(find.text('Open'));
      await tester.pump();
      sender.devices(_receivers);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-stop')), findsOneWidget);
      await tester.tap(find.text('Stop casting'));
      await tester.pumpAndSettle();
      expect(lastCall('disconnect'), isNull);
      expect(output.connected, isFalse);
      expect(find.text('Stop casting'), findsNothing);
    });

    testWidgets('$style lists only the kinds it is asked for', (tester) async {
      // A Google Cast session belongs to Google's dialog on Android.
      await output.initialize();
      sender.sent.add({
        'connected': true,
        'deviceId': 'tv-1',
        'deviceName': 'Living Room',
        'host': '192.0.2.10',
        'kind': 'cast',
      });
      await open(tester, mornye: mornye, kinds: CastKind.others);
      expect(find.text('Other TVs and speakers'), findsOneWidget);
      expect(
        find.text(
          'AirPlay, DLNA, FCast and BluOS devices on the same Wi-Fi network',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Looking for AirPlay, DLNA, FCast and BluOS devices…'),
        findsOneWidget,
      );
      expect(lastCall('discover'), {
        'on': true,
        'kinds': ['airplay', 'dlna', 'fcast', 'bluos', 'roku'],
      });

      sender.devices(_receivers);
      await tester.pumpAndSettle();
      expect(find.text('Living Room'), findsNothing);
      expect(find.text('Kitchen'), findsOneWidget);
      expect(find.text('Den'), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-stop')), findsNothing);
      await tester.tap(find.text('Den'));
      await tester.pumpAndSettle();
      expect(lastCall('connect'), {'deviceId': 'fcast:den'});
      expect(output.kind, CastKind.fcast);
    });

    testWidgets('$style connects to a BluOS player by endpoint', (
      tester,
    ) async {
      await open(tester, mornye: mornye, kinds: CastKind.others);
      sender.devices(_receivers);
      await tester.pumpAndSettle();
      await tester.tap(find.text('NODE'));
      await tester.pumpAndSettle();
      expect(lastCall('connect'), {'deviceId': 'bluos:192.0.2.30:11000'});
      expect(output.kind, CastKind.bluos);
    });
  }

  for (final computer in [true, false]) {
    testWidgets(
      computer
          ? 'a Mornye computer panel searches quietly and ends in Done'
          : 'a Mornye phone keeps its searching row',
      (tester) async {
        debugDesktopPlatformOverride = computer;
        addTearDown(() => debugDesktopPlatformOverride = null);
        output.dispose();
        output = CastOutput(
          transport: _FailingConnect(sender),
          nativePicker: false,
        );
        await open(tester, mornye: true);
        final panel = find.byKey(const ValueKey('cast-device-desktop'));
        if (!computer) {
          expect(panel, findsNothing);
          expect(find.byType(DesktopPushButton), findsNothing);
          return;
        }
        expect(panel, findsOneWidget);
        final searching = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('cast-device-searching')),
            matching: find.byType(Text),
          ),
        );
        expect(searching.style?.fontSize, 12);
        expect(searching.textAlign, TextAlign.center);

        sender.devices(_receivers);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Den'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final notice = find.descendant(
          of: find.byKey(const ValueKey('cast-notice')),
          matching: find.byType(Text),
        );
        expect(tester.widget<Text>(notice).style?.fontSize, 12);
        // The notice lines up with the panel title, 24 pt in.
        expect(tester.getTopLeft(notice).dx - tester.getTopLeft(panel).dx, 24);

        await tester.tap(find.widgetWithText(DesktopPushButton, 'Done'));
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(lastCall('discover'), {'on': false});
      },
    );
  }

  for (final (reason, notice) in [
    ('BLUOS_SETUP_REQUIRED', 'Set up this player in the BluOS app first.'),
    (
      'BLUOS_PRIMARY_REQUIRED',
      'Select the primary player of this BluOS group.',
    ),
  ]) {
    testWidgets('BluOS offers guidance for $reason', (tester) async {
      output.dispose();
      output = CastOutput(
        transport: _FailingConnect(sender, reason: reason),
        nativePicker: false,
      );
      await open(tester, mornye: false);
      sender.devices(_receivers);
      await tester.pumpAndSettle();
      await tester.tap(find.text('NODE'));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsOneWidget);
      expect(output.connected, isFalse);
    });
  }

  for (final (reason, notice) in [
    (
      'AIRPLAY_PAIRING_REQUIRED',
      'Den only takes music from its own home. In the Home app, allow anyone '
          'on the same network to play on speakers and TVs.',
    ),
    ('AIRPLAY_BUSY', 'Den is playing something from another device.'),
  ]) {
    testWidgets('AirPlay offers guidance for $reason', (tester) async {
      output.dispose();
      output = CastOutput(
        transport: _FailingConnect(sender, reason: reason),
        nativePicker: false,
      );
      await open(tester, mornye: false);
      sender.devices(const [
        {'id': 'airplay:A1', 'name': 'Den', 'kind': 'airplay'},
      ]);
      await tester.pumpAndSettle();
      expect(find.text('AirPlay'), findsOneWidget);
      await tester.tap(find.text('Den'));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsOneWidget);
      expect(output.connected, isFalse);
    });
  }

  for (final (reason, notice) in [
    (
      'SPOTIFY_CONNECT_REFUSED',
      'Spotify did not let Den play. Choosing songs on other devices can take '
          'Premium.',
    ),
    (
      'SPOTIFY_CONNECT_GROUPED',
      'Den plays in a group. Choose the group, or take the speaker out of it '
          'first.',
    ),
    ('SPOTIFY_CONNECT_UNREACHABLE', 'Could not connect to Den'),
  ]) {
    testWidgets('a speaker of Spotify offers guidance for $reason', (
      tester,
    ) async {
      output.dispose();
      output = CastOutput(
        transport: _FailingConnect(sender, reason: reason),
        nativePicker: false,
      );
      await open(tester, mornye: false, kinds: CastKind.others);
      sender.devices(const [
        {'id': 'spotify:a1', 'name': 'Den', 'kind': 'spotify'},
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Spotify Connect'), findsOneWidget);
      await tester.tap(find.text('Den'));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsOneWidget);
      expect(output.connected, isFalse);
    });
  }

  for (final (name, reason, first, again, given) in [
    (
      'code',
      'AIRPLAY_CODE_REQUIRED',
      'Enter the code shown on Den. This is needed only once.',
      'That was not the code. Enter the one shown on Den now.',
      '4711',
    ),
    (
      'password',
      'AIRPLAY_PASSWORD_REQUIRED',
      'Enter the password of Den.',
      'That was not the password. Try again.',
      'secret',
    ),
  ]) {
    testWidgets('AirPlay asks for the $name and keeps what opened it', (
      tester,
    ) async {
      output.dispose();
      final guarded = _GuardedConnect(sender, reason, name, given);
      output = CastOutput(transport: guarded, nativePicker: false);
      await open(tester, mornye: false);
      sender.devices(const [
        {'id': 'airplay:A1', 'name': 'Den', 'kind': 'airplay'},
      ]);
      await tester.pumpAndSettle();

      // Put off, the question leaves no complaint.
      await tester.tap(find.text('Den'));
      await tester.pumpAndSettle();
      expect(find.text(first), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-notice')), findsNothing);

      await tester.tap(find.text('Den'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), 'wrong');
      await tester.pump();
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(find.text(again), findsOneWidget);
      await tester.enterText(find.byType(EditableText), given);
      await tester.pump();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).obscureText,
        name == 'password',
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(find.byType(CastDeviceList), findsNothing);

      // The next time nobody is asked.
      guarded.asked.clear();
      await output.connect('airplay:A1');
      expect(guarded.asked.single, {
        'deviceId': 'airplay:A1',
        if (name == 'code') 'pairing': 'kept' else 'password': given,
      });
      await output.connect('dlna:1');
      expect(guarded.asked.last, {'deviceId': 'dlna:1'});
    });
  }

  testWidgets('a search that finds nothing says what to check', (tester) async {
    const searching =
        'Looking for Google Cast, AirPlay, DLNA, FCast and BluOS devices…';
    const nothing =
        'No devices found yet. Check that the TV or speaker is on and on '
        'the same Wi-Fi as this device.';
    await open(tester, mornye: false);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text(searching), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text(nothing), findsOneWidget);
    expect(find.text(searching), findsNothing);
    // Discovery keeps running.
    expect(lastCall('discover'), {'on': true});

    sender.devices(_receivers);
    await tester.pump();
    expect(find.text('Living Room'), findsOneWidget);
    expect(find.text(nothing), findsNothing);

    // An emptied list waits again before it says so.
    sender.devices(const []);
    await tester.pump();
    expect(find.text(searching), findsOneWidget);
    await tester.pump(const Duration(seconds: 14));
    expect(find.text(searching), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(nothing), findsOneWidget);
  });

  for (final mornye in [false, true]) {
    testWidgets('a failed connect stays open and says so in the sheet '
        '(${mornye ? 'Mornye' : 'Material'})', (tester) async {
      output.dispose();
      final failing = output = CastOutput(
        transport: _FailingConnect(sender),
        nativePicker: false,
      );
      await open(tester, mornye: mornye);
      sender.devices(_receivers);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Den'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // A page message would sit behind the open sheet.
      expect(
        find.descendant(
          of: find.byType(CastDeviceList),
          matching: find.text('Could not connect to Den'),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('Den'), findsOneWidget);
      expect(failing.connected, isFalse);
    });
  }
}

class _FailingConnect implements CastTransport {
  _FailingConnect(this.inner, {this.reason});

  final _FakeSender inner;
  final String? reason;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) =>
      method == 'connect'
      ? Future.error(
          reason == null
              ? StateError('unreachable')
              : PlatformException(code: 'CAST_UNAVAILABLE', message: reason),
        )
      : inner.invoke(method, arguments);

  @override
  Stream<Object?> events() => inner.events();
}

/// Lets in only who brings [secret] as [name], or the pairing it gave.
class _GuardedConnect implements CastTransport {
  _GuardedConnect(this.inner, this.reason, this.name, this.secret);

  final _FakeSender inner;
  final String reason;
  final String name;
  final String secret;
  final asked = <Map<String, Object?>>[];

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (method != 'connect') return inner.invoke(method, arguments);
    asked.add({...?arguments});
    if (arguments?['deviceId'] != 'airplay:A1') return null;
    if (arguments?['pairing'] == 'kept') return null;
    if (arguments?[name] != secret) {
      throw PlatformException(code: 'CAST_UNAVAILABLE', message: reason);
    }
    return name == 'code' ? {'pairing': 'kept'} : null;
  }

  @override
  Stream<Object?> events() => inner.events();
}
