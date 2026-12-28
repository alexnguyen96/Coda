import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/screens/music_recognition_screen.dart';
import 'package:mornye/screens/settings/settings_tab.dart';
import 'package:mornye/services/shell_navigation_service.dart';

import 'support/coda_app.dart';

void main() {
  setUpCoda();

  testWidgets('Settings opens Identify Song and Search takes its answer', (
    tester,
  ) async {
    await pumpCoda(tester);
    ShellNavigationService.requestTab(ShellTab.settings);
    await settleCoda(tester, 60);
    expect(find.byType(SettingsTab), findsOneWidget);
    await tester.tap(find.text('Identify Song'));
    await settleCoda(tester, 60);
    final page = find.byType(MusicRecognitionScreen);
    expect(page, findsOneWidget);

    Navigator.of(tester.element(page)).pop('Blue Ann');
    await settleCoda(tester, 120);
    expect(find.byType(SettingsTab), findsNothing);
    expect(find.text('Blue Ann'), findsWidgets);
  });
}
