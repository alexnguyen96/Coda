import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/screens/onboarding/coda_onboarding.dart';
import 'package:mornye/screens/onboarding/onboarding_step.dart';

import 'support/coda_app.dart';
import 'support/fake_onboarding_setup.dart';

void main() {
  setUpCoda();

  late FakeOnboardingSetup setup;
  var done = 0;
  setUp(() {
    setup = FakeOnboardingSetup();
    done = 0;
  });

  Future<void> open(
    WidgetTester tester, {
    bool tour = false,
    OnboardingPage? page,
    bool paper = false,
    Size size = codaPhone,
  }) async {
    await pumpCoda(
      tester,
      paper: paper,
      size: size,
      home: CodaOnboarding(
        setup: tour ? null : setup,
        firstPage: page,
        onDone: () async {
          done++;
          return true;
        },
      ),
    );
    await settleCoda(tester);
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.tap(find.text(text));
    await settleCoda(tester);
  }

  for (final (paper, size) in [(false, codaPhone), (true, codaKompakt)]) {
    testWidgets('asks for everything setup needs, then opens the app'
        '${paper ? ' on paper' : ''}', (tester) async {
      await open(tester, paper: paper, size: size);
      expect(find.text('Welcome to Coda'), findsOneWidget);
      await tap(tester, 'Get Started');

      await tap(tester, 'Deutsch');
      expect(setup.locale, 'de');
      await tap(tester, 'Next');

      // Songs cannot be kept without storage, so Next asks for it.
      await tap(tester, 'Next');
      expect(setup.allowed, contains(SetupTicket.storage));
      await tap(tester, 'Next');

      expect(find.text('Give your music a home'), findsOneWidget);
      expect(setup.saves, 0);
      await tap(tester, 'Use Default');
      expect(setup.folder, isNotNull);
      expect(setup.folderIsOwnChoice, isFalse);
      await tap(tester, 'Select Folder');
      expect(setup.folderRequests, 1);
      await tap(tester, 'Next');
      expect(setup.saves, 1);

      expect(find.text('Ready when you are'), findsOneWidget);
      expect(find.textContaining('Settings › Extensions'), findsOneWidget);
      expect(done, 0);
      await tap(tester, 'Open Coda');
      expect(done, 1);
      expect(tester.takeException(), isNull);
    });
  }

  /// How much of its corner the button named [text] rounds: 1 is a pill.
  double roundness(WidgetTester tester, String text) {
    final button = find.widgetWithText(CupertinoButton, text);
    final corner = tester
        .widget<CupertinoButton>(button)
        .borderRadius!
        .topLeft
        .x;
    return (corner / (tester.getSize(button).height / 2)).clamp(0, 1);
  }

  testWidgets('the buttons are pills one over the other', (tester) async {
    await open(tester);
    final start = tester.getRect(
      find.widgetWithText(CupertinoButton, 'Get Started'),
    );
    final restore = tester.getRect(
      find.widgetWithText(CupertinoButton, 'Restore a backup'),
    );
    expect(roundness(tester, 'Get Started'), 1);
    expect(roundness(tester, 'Restore a backup'), 1);
    for (final button in [start, restore]) {
      expect(button.center.dx, closeTo(codaPhone.width / 2, 1));
      expect(button.height, greaterThanOrEqualTo(44));
      expect(button.width, lessThan(codaPhone.width * .75));
    }
    expect(restore.top, greaterThan(start.bottom));
    await tap(tester, 'Get Started');
    expect(roundness(tester, 'Next'), 1);
  });

  testWidgets('on paper the button stays wide and square', (tester) async {
    await open(tester, paper: true, size: codaKompakt);
    final start = tester.getRect(
      find.widgetWithText(CupertinoButton, 'Get Started'),
    );
    expect(roundness(tester, 'Get Started'), lessThan(.4));
    expect(start.width, codaKompakt.width - 40);
    expect(
      tester.getRect(find.text('Restore a backup')).bottom,
      lessThan(start.top),
    );
  });

  testWidgets('a restored backup ends on the folder and stores it', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Restore a backup');
    expect(setup.backupRestored, isTrue);
    await open(tester, page: OnboardingPage.folder);
    await tap(tester, 'Select Folder');
    await tap(tester, 'Open Coda');
    expect(setup.saves, 1);
    expect(done, 1);
  });

  testWidgets('the system goes back a page, and a run goes on where it was', (
    tester,
  ) async {
    await open(tester, page: OnboardingPage.language);
    expect(find.text('Choose your language'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settleCoda(tester);
    expect(find.text('Welcome to Coda'), findsOneWidget);
    expect(setup.remembered.last, OnboardingPage.welcome);
  });

  testWidgets('shows the tour alone', (tester) async {
    await open(tester, tour: true, page: OnboardingPage.find);
    expect(find.text('Ready when you are'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    await tap(tester, 'Open Coda');
    expect(done, 1);
  });
}
