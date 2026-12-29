import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/screens/settings/settings_tab.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/widgets/coda/coda_search_field.dart';

import 'support/coda_app.dart';

void main() {
  setUpCoda();

  testWidgets('the cross empties the search of Settings', (tester) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.settings);
    await settleCoda(tester, 60);
    final field = find.descendant(
      of: find.byType(SettingsTab),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'backup');
    await settleCoda(tester, 30);
    expect(find.text('Appearance'), findsNothing);

    await tester.tap(find.byTooltip('Clear'));
    await settleCoda(tester, 30);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.byTooltip('Clear'), findsNothing);
  });

  testWidgets('the cross keeps the keyboard, a tap elsewhere closes it', (
    tester,
  ) async {
    final text = TextEditingController(text: 'words');
    final focus = FocusNode();
    addTearDown(text.dispose);
    addTearDown(focus.dispose);
    var cleared = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              CodaSearchField(
                controller: text,
                focusNode: focus,
                hintText: 'Search',
                clearTooltip: 'Clear',
                onClear: () => cleared++,
              ),
              const SizedBox(height: 200, child: Text('elsewhere')),
            ],
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect((text.text, cleared, focus.hasFocus), ('', 1, true));
    await tester.tapAt(const Offset(300, 300));
    await tester.pump();
    expect(focus.hasFocus, isFalse);
  });

  testWidgets('all of the box takes a tap, a button in it keeps its own', (
    tester,
  ) async {
    final text = TextEditingController();
    final focus = FocusNode();
    addTearDown(text.dispose);
    addTearDown(focus.dispose);
    var picked = 0;
    Future<void> pump({Widget? leading}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CodaSearchField(
            controller: text,
            focusNode: focus,
            hintText: 'Search',
            clearTooltip: 'Clear',
            onClear: () {},
            leading: leading,
          ),
        ),
      ),
    );
    Future<bool> opens(Offset at) async {
      focus.unfocus();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      return focus.hasFocus;
    }

    await pump();
    final box = tester.getRect(find.byType(CodaSearchField));
    final magnifier = tester.getCenter(find.byType(Icon));
    for (final at in [
      magnifier,
      box.topLeft + const Offset(2, 2),
      box.topCenter + const Offset(0, 2),
      box.bottomCenter - const Offset(0, 2),
      box.bottomRight - const Offset(2, 2),
    ]) {
      expect(await opens(at), isTrue, reason: '$at');
    }

    await pump(
      leading: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => picked++,
        child: const SizedBox(width: 30, height: 30),
      ),
    );
    expect(await opens(box.centerLeft + const Offset(15, 0)), isFalse);
    expect(picked, 1);
  });

  testWidgets('Search takes a tap just beside its field', (tester) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.search);
    await settleCoda(tester, 60);
    final field = find.byType(CodaSearchField);
    final box = tester.getRect(field);
    final focus = tester.widget<CodaSearchField>(field).focusNode!;
    // The bar is drawn as before.
    expect(box.height, 34);
    for (final at in [
      box.topCenter - const Offset(0, 6),
      box.bottomCenter + const Offset(0, 6),
      box.centerLeft - const Offset(10, 0),
    ]) {
      await tester.tapAt(at);
      await settleCoda(tester, 30);
      expect(focus.hasFocus, isTrue, reason: '$at');
      focus.unfocus();
      await settleCoda(tester, 30);
    }
    // The switch under it and the menu beside it keep their own.
    await tester.tap(find.byKey(const ValueKey('search-scope')));
    await settleCoda(tester, 30);
    expect(focus.hasFocus, isFalse);
    await tester.tap(
      find.descendant(
        of: find.ancestor(of: field, matching: find.byType(SliverAppBar)),
        matching: find.byTooltip('Show menu'),
      ),
    );
    await settleCoda(tester, 30);
    expect(focus.hasFocus, isFalse);
    expect(find.text('Paste'), findsOneWidget);
  });
}
