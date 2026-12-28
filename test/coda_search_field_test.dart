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
}
