import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/screens/player_page_sign_in_screen.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/player_visit.dart';

import 'support/fake_player_page.dart';

void main() {
  late FakePlayerPage page;
  bool? result;

  Future<void> show(WidgetTester tester, {bool skips = false}) async {
    page = FakePlayerPage();
    result = null;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await Navigator.of(context).push(
              MaterialPageRoute<bool>(
                builder: (_) => PlayerPageSignInScreen(
                  visit: PlayerVisit(
                    address: Uri.https('accounts.example.invalid', '/login'),
                    rules: const PageRules(account: 'example'),
                    about: 'Sign in here',
                    done: () async => page.cookies.isNotEmpty,
                    skip: skips ? () => page.done.add('skip') : null,
                  ),
                  page: page,
                  view: const Text('The page'),
                ),
              ),
            ),
            child: const Text('Go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
  }

  testWidgets('ends once the listener is signed in', (tester) async {
    await show(tester);
    expect(page.done, ['open accounts.example.invalid']);
    expect(find.text('Sign in here'), findsOneWidget);
    expect(find.text('accounts.example.invalid'), findsOneWidget);

    page.tell(PageEvent.address, 'https://id.example.invalid/code');
    await tester.pumpAndSettle();
    expect(find.text('id.example.invalid'), findsOneWidget);

    page.cookies.add('pass');
    page.tell(PageEvent.address, 'https://play.example.invalid/');
    await tester.pumpAndSettle();
    expect(find.text('Go'), findsOneWidget);
    expect(result, isTrue);
    // It goes on to play with the page.
    expect(page.done, hasLength(1));
  });

  testWidgets('the page is closed when the listener leaves', (tester) async {
    await show(tester);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(page.done.last, 'close');
  });

  testWidgets('a page can be done without going anywhere', (tester) async {
    await show(tester);
    expect(find.text('As a Guest'), findsNothing);
    page.cookies.add('pass');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('a sign-in that is no must can be skipped', (tester) async {
    await show(tester, skips: true);
    await tester.tap(find.text('As a Guest'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(page.done, ['open accounts.example.invalid', 'skip']);
  });

  testWidgets('a page that did not load can be tried again', (tester) async {
    await show(tester);
    page.tell(PageEvent.failed, 'no network');
    await tester.pumpAndSettle();
    expect(find.text('The page'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('The page'), findsOneWidget);
    expect(page.done, hasLength(2));
  });

  test('the page talks to the phone and hears from it', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(PlayerPage.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method} ${call.arguments}');
      return call.method == 'hasCookie' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final page = PlayerPage(offered: true);
    final news = <PageNews>[];
    page.news.listen(news.add);

    await page.open(
      Uri.https('play.example.invalid', '/'),
      rules: const PageRules(
        account: 'example',
        blocked: ['ads.example.invalid'],
        script: '1',
      ),
    );
    await page.mute(true);
    final site = Uri.https('play.example.invalid');
    expect(await page.hasCookie('example', site, 'pass'), isTrue);
    expect(await page.run('1'), isNull);
    expect(calls, [
      'open {address: https://play.example.invalid/, account: example, '
          'blocked: [ads.example.invalid], script: 1, sites: []}',
      // Not every web view can be silenced; the page does it then.
      'mute true',
      'run ${hushCall(true)}',
      'hasCookie {account: example, site: https://play.example.invalid, '
          'name: pass}',
      'run 1',
    ]);

    Future<void> hear(String method, [Object? about]) =>
        messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, about)),
          (_) {},
        );
    await hear('address', 'https://play.example.invalid/a');
    await hear('gone');
    await hear('something new');
    expect(news, [
      (event: PageEvent.address, about: 'https://play.example.invalid/a'),
      (event: PageEvent.gone, about: ''),
    ]);
  });
}
