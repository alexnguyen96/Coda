import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/screens/repo_tab.dart';
import 'package:mornye/screens/settings/settings_tab.dart';
import 'package:mornye/services/shell_navigation_service.dart';

import 'support/coda_app.dart';

void main() {
  setUpCoda();

  testWidgets('Browse names the Repo and opens it', (tester) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.browse);
    await settleCoda(tester, 60);
    await tester.tap(find.text('Repo'));
    await settleCoda(tester, 60);
    expect(find.byType(RepoTab), findsOneWidget);
    expect(find.text('Extension Repo'), findsWidgets);
  });

  testWidgets('Browse without an extension leads to the Repo', (tester) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.browse);
    await settleCoda(tester, 60);
    await tester.tap(find.text('Get extensions'));
    await settleCoda(tester, 60);
    expect(find.byType(RepoTab), findsOneWidget);
    expect(find.byType(SettingsTab), findsNothing);
  });

  testWidgets('Settings opens the Repo and comes back', (tester) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.settings);
    await settleCoda(tester, 60);
    final row = find.text('Extension Repo');
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find
          .descendant(
            of: find.byType(SettingsTab),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settleCoda(tester, 10);
    await tester.tap(row);
    await settleCoda(tester, 60);
    expect(find.byType(RepoTab), findsOneWidget);
    await tester.pageBack();
    await settleCoda(tester, 60);
    expect(find.byType(RepoTab), findsNothing);
    expect(find.byType(SettingsTab), findsOneWidget);
  });
}
