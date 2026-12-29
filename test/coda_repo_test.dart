import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/screens/repo/repo_suggestions.dart';
import 'package:mornye/screens/repo/repositories_screen.dart';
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

  testWidgets('a suggested repository is added with one tap', (tester) async {
    const registry =
        'https://raw.githubusercontent.com/mornyeapp/Mornye-Extension/main/registry.json';
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.zarz.mornye/backend'),
      (call) async {
        switch (call.method) {
          case 'resolveRepoRegistryUrl':
            asked.add((call.arguments as Map)['registry_url']);
            return registry;
          case 'getRepoCatalog':
            return jsonEncode({
              'sources': [
                {'registry_url': registry, 'name': 'Example', 'count': 0},
              ],
              'extensions': <Object>[],
            });
        }
        return null;
      },
    );
    await pumpCoda(tester, home: const RepoTab());
    await settleCoda(tester, 60);
    for (final url in suggestedRepositories) {
      expect(find.text(url.replaceFirst('https://', '')), findsOneWidget);
    }
    final chosen = suggestedRepositories.last;
    await tester.tap(find.text(chosen.replaceFirst('https://', '')));
    await settleCoda(tester, 60);
    expect(asked, [chosen]);
    // The form is gone, and with it the suggestions.
    expect(find.text('Suggested'), findsNothing);

    unawaited(showAddRepositoryDialog(tester.element(find.byType(RepoTab))));
    await settleCoda(tester, 60);
    expect(find.text('Add Extension Repository'), findsOneWidget);
    expect(find.text('Suggested'), findsNothing);
  });
}
