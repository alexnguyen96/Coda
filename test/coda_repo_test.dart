import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/repo_provider.dart';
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

  testWidgets('a suggested address fills the field, and returns once removed', (
    tester,
  ) async {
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
    Finder suggestion(String url) =>
        find.text(url.replaceFirst('https://', ''));
    String typed() =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    await pumpCoda(tester, home: const RepoTab());
    await settleCoda(tester, 60);
    for (final url in suggestedRepositories) {
      expect(suggestion(url), findsOneWidget);
    }

    // The button without an address says so, until one is chosen.
    final add = find.text('Add Repository');
    await tester.tap(add);
    await settleCoda(tester, 10);
    expect(find.text('Enter the repository address first'), findsOneWidget);
    for (final url in suggestedRepositories) {
      await tester.tap(suggestion(url));
      await settleCoda(tester, 10);
      expect(typed(), url);
    }
    expect(find.text('Enter the repository address first'), findsNothing);
    expect(asked, isEmpty);

    await tester.tap(add);
    await settleCoda(tester, 60);
    expect(asked, [suggestedRepositories.last]);
    // The form is gone, and with it the suggestions.
    expect(find.text('Suggested'), findsNothing);

    unawaited(showAddRepositoryDialog(tester.element(find.byType(RepoTab))));
    await settleCoda(tester, 60);
    expect(find.text('Add Extension Repository'), findsOneWidget);
    expect(find.text('Suggested'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await settleCoda(tester, 60);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RepoTab)),
    );
    await tester.runAsync(
      () => container.read(repoProvider.notifier).removeRegistryUrl(registry),
    );
    await settleCoda(tester, 60);
    expect(typed(), isEmpty);
    for (final url in suggestedRepositories) {
      expect(suggestion(url), findsOneWidget);
    }
  });

  testWidgets('the dialog takes a suggested address without adding it', (
    tester,
  ) async {
    await pumpCoda(tester, home: const Scaffold(body: SizedBox.expand()));
    await settleCoda(tester, 10);
    unawaited(
      showAddRepositoryDialog(tester.element(find.byType(SizedBox).first)),
    );
    await settleCoda(tester, 60);
    final url = suggestedRepositories.first;
    await tester.tap(find.text(url.replaceFirst('https://', '')));
    await settleCoda(tester, 30);
    expect(find.text('Add Extension Repository'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      url,
    );
  });
}
