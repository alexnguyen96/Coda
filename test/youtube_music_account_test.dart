import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/player_page_sign_in_screen.dart';
import 'package:mornye/screens/settings/accounts_page.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/youtube_music_client.dart';

import 'support/coda_app.dart';

const _service = LibraryService.youtubeMusic;

class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this._initial, [this._connected]);

  final ServiceLibraryState _initial;
  final void Function()? _connected;

  @override
  ServiceLibraryState build() => _initial;

  @override
  Future<bool> usePage() async {
    _connected?.call();
    state = state.copyWith(user: () => 'Ann', problem: () => null);
    return true;
  }
}

void main() {
  setUpCoda();
  final calls = <String>[];
  late String? cookies;
  late _Account account;
  var connects = 0;

  Future<void> pump(
    WidgetTester tester, {
    ServiceProblem? problem,
    bool offered = true,
  }) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const page = MethodChannel(PlayerPage.channelName);
    messenger
      ..setMockMethodCallHandler(page, (call) async {
        calls.add(call.method);
        if (call.method == 'forget') cookies = null;
        return call.method == 'cookies' ? cookies : null;
      })
      ..setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async => null,
      );
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(page, null)
        ..setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    account = _Account(
      _service,
      ServiceLibraryState(loaded: true, problem: problem),
      () => connects++,
    );
    await pumpCoda(
      tester,
      home: const AccountsPage(),
      overrides: [
        for (final other in LibraryService.values)
          serviceLibraryProvider(other).overrideWith(
            () => other == _service
                ? account
                : _Account(other, const ServiceLibraryState(loaded: true)),
          ),
        youTubeMusicSignInProvider.overrideWithValue(
          YouTubeMusicSignIn(PlayerPage(offered: offered)),
        ),
      ],
    );
    await settleCoda(tester);
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await settleCoda(tester);
    final row = find.text('Connect YouTube Music').first;
    await tester.ensureVisible(row);
    await settleCoda(tester);
    await tester.tap(row);
    await settleCoda(tester);
  }

  setUp(() {
    connects = 0;
    calls.clear();
    cookies = null;
  });

  testWidgets('its own page takes the sign-in', (tester) async {
    await pump(tester);
    await connect(tester);
    expect(find.byType(PlayerPageSignInScreen), findsOneWidget);
    expect(find.text('accounts.google.com'), findsOneWidget);
    expect(find.textContaining('does not document'), findsOneWidget);

    cookies = 'SAPISID=key';
    PlayerPage.instance.hear(PageEvent.address, 'https://music.youtube.com/');
    await settleCoda(tester);
    expect(find.byType(PlayerPageSignInScreen), findsNothing);
    expect(connects, 1);
    expect(calls, contains('close'));
    expect(find.text('Ann'), findsOneWidget);
  });

  testWidgets('leaving the page connects nothing', (tester) async {
    await pump(tester);
    await connect(tester);
    await tester.tap(find.byTooltip('Close'));
    await settleCoda(tester);
    expect(find.byType(PlayerPageSignInScreen), findsNothing);
    expect(connects, 0);
  });

  testWidgets('a sign-in of the player here counts, until it runs out', (
    tester,
  ) async {
    cookies = 'SAPISID=key';
    await pump(tester);
    await connect(tester);
    expect(connects, 1);
    expect(calls, isNot(contains('open')));
  });

  testWidgets('one that has run out is asked for anew', (tester) async {
    cookies = 'SAPISID=old';
    await pump(tester, problem: ServiceProblem.signedOut);
    await connect(tester);
    expect(calls.where((call) => call == 'forget' || call == 'open'), [
      'forget',
      'open',
    ]);
    expect(find.byType(PlayerPageSignInScreen), findsOneWidget);
  });

  testWidgets('a device without web views does not offer it', (tester) async {
    await pump(tester, offered: false);
    expect(find.text('Connect Spotify', skipOffstage: false), findsWidgets);
    expect(find.text('YouTube Music', skipOffstage: false), findsNothing);
  });
}
