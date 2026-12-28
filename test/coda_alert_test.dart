import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_choice_chip.dart';
import 'package:mornye/widgets/app_content_card.dart';
import 'package:mornye/widgets/coda/coda_alert.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_paper_edge.dart';
import 'package:mornye/widgets/settings_group.dart';

import 'support/coda_app.dart';

void main() {
  setUpCoda();

  late BuildContext page;
  Future<void> open(
    WidgetTester tester, {
    bool paper = false,
    Widget child = const SizedBox(),
  }) async {
    await pumpCoda(
      tester,
      paper: paper,
      size: paper ? codaKompakt : codaPhone,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            page = context;
            return Center(child: child);
          },
        ),
      ),
    );
    await settleCoda(tester);
  }

  Future<bool> ask({String confirm = 'Delete', String? cancel}) =>
      showAppConfirmDialog(
        page,
        title: 'Delete playlist?',
        message: 'Its songs stay in your library.',
        confirmLabel: confirm,
        cancelLabel: cancel,
        destructive: true,
      );

  testWidgets('two short answers stand next to each other', (tester) async {
    await open(tester);
    final answer = ask();
    await settleCoda(tester);
    final cancel = tester.getRect(find.text('Cancel'));
    final delete = tester.getRect(find.text('Delete'));
    expect(cancel.center.dy, delete.center.dy);
    expect(cancel.right, lessThan(delete.left));
    expect(
      tester.getSize(find.byType(CodaAlertButton).first).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.text('Delete'));
    await settleCoda(tester);
    expect(await answer, isTrue);
  });

  testWidgets('long answers stack, with the one that acts on top', (
    tester,
  ) async {
    await open(tester);
    final answer = ask(
      confirm: 'Delete the playlist and its files',
      cancel: 'Keep everything as it is',
    );
    await settleCoda(tester);
    final keep = find.text('Keep everything as it is');
    expect(
      tester.getCenter(find.text('Delete the playlist and its files')).dy,
      lessThan(tester.getCenter(keep).dy),
    );
    await tester.tap(keep);
    await settleCoda(tester);
    expect(await answer, isFalse);
  });

  testWidgets('on paper nothing dims the page and lines set things off', (
    tester,
  ) async {
    await open(
      tester,
      paper: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppContentCard(child: Text('A card')),
          AppChoiceChip(
            label: const Text('Pop'),
            selected: false,
            onSelected: (_) {},
          ),
        ],
      ),
    );
    for (final label in ['A card', 'Pop']) {
      expect(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(CodaPaperEdge),
        ),
        findsOneWidget,
      );
    }
    final card = tester.widget<Material>(
      find
          .ancestor(of: find.text('A card'), matching: find.byType(Material))
          .first,
    );
    expect(card.color, Colors.white);

    final answer = ask();
    await settleCoda(tester);
    final barriers = tester.widgetList<ModalBarrier>(find.byType(ModalBarrier));
    expect(barriers.map((barrier) => barrier.color?.a ?? 0), everyElement(0));
    // A tap beside the alert still closes it.
    await tester.tapAt(const Offset(10, 40));
    await settleCoda(tester);
    expect(await answer, isFalse);
  });

  testWidgets('short choices are segments, long ones keep two lines', (
    tester,
  ) async {
    var chosen = 0;
    Widget choice(List<String> labels) => SettingsSegmentedChoice<int>(
      options: [
        for (final (i, label) in labels.indexed)
          SettingsSegmentOption(value: i, label: label),
      ],
      selected: chosen,
      onChanged: (value) => chosen = value,
    );
    await open(tester, child: choice(['7 days', '30 days', '2026']));
    expect(find.byType(CodaSegmentedControl), findsOneWidget);
    await tester.tap(find.text('30 days'));
    expect(chosen, 1);
    await open(
      tester,
      child: choice(['A choice with a long name', 'Another one, longer still']),
    );
    expect(find.byType(CodaSegmentedControl), findsNothing);
    expect(find.byType(SettingsChoiceChip), findsNWidgets(2));
  });
}
