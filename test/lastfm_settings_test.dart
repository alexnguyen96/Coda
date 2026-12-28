import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/lastfm/lastfm_key_store.dart';
import 'package:mornye/services/lastfm/lastfm_service.dart';
import 'package:mornye/services/lastfm/lastfm_store.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/lastfm_settings.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/lastfm_fakes.dart';

void main() {
  for (final mornye in [false, true]) {
    testWidgets(
      'Last.fm account and playback controls follow the selected style ($mornye)',
      (tester) async {
        final store = MemoryLastfmStore()..session = null;
        final api = FakeLastfmApi();
        final opened = <Uri>[];
        final service = LastfmService(
          api: api,
          store: store,
          openBrowser: (url) async {
            opened.add(url);
            return true;
          },
        );
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: mornye
                  ? MornyeTheme.build(Brightness.dark)
                  : AppTheme.dark(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: MornyeSettingsTheme(
                    child: LastfmSettings(service: service),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Connect Last.fm'));
          await tester.pumpAndSettle();
          expect(opened.single.host, 'www.last.fm');
          expect(find.text('Finish connecting'), findsOneWidget);
          await tester.tap(find.text('Finish connecting'));
          await tester.pumpAndSettle();
          expect(find.text('listener'), findsOneWidget);
          expect(find.text('Disconnect Last.fm'), findsOneWidget);
          final switches = tester
              .widgetList<SettingsSwitchItem>(find.byType(SettingsSwitchItem))
              .toList();
          expect(switches.map((widget) => widget.title), [
            'Scrobbling',
            'Show Now Playing',
          ]);
          expect(
            find.textContaining('Turn on Scrobbling first.'),
            findsNothing,
          );
          switches.first.onChanged!(false);
          await tester.pumpAndSettle();
          expect(service.enabled, isFalse);
          // The greyed Now Playing switch says why.
          expect(
            find.text(
              'Show the current song on your Last.fm profile.\n\n'
              'Turn on Scrobbling first.',
            ),
            findsOneWidget,
          );
          await tester.tap(find.text('Disconnect Last.fm'));
          await tester.pumpAndSettle();
          expect(find.text('Connect Last.fm'), findsOneWidget);
          expect(store.session, isNull);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          final closing = service.close();
          await tester.pump();
          await closing;
        }
      },
    );
  }

  testWidgets(
    'unconfigured builds explain availability without exposing developer fields',
    (tester) async {
      final api = FakeLastfmApi(configured: false);
      final service = LastfmService(
        api: api,
        store: MemoryLastfmStore()..session = null,
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: LastfmSettings(service: service)),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Last.fm is unavailable in this build.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Connect Last.fm'));
        expect(api.tokenRequests, 0);
        expect(find.byType(TextField), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final closing = service.close();
        await tester.pump();
        await closing;
      }
    },
  );

  testWidgets('an account without a key still offers to enter one', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final service = LastfmService(
      api: FakeLastfmApi(configured: false),
      store: MemoryLastfmStore(),
      keys: const LastfmKeyStore(),
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: LastfmSettings(service: service),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.connected, isTrue);
      await tester.tap(find.byKey(const ValueKey('lastfm-keys')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      final closing = service.close();
      await tester.pump();
      await closing;
    }
  });

  testWidgets('beside Mornye, Connect asks for a key and secret of its own', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'lastfm_session_v1': '{"name":"theirs","key":"session-key"}',
    });
    SharedPreferences.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('lastfm-settings-');
    addTearDown(() => root.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final opened = <Uri>[];
    final service = LastfmService(
      api: FakeLastfmApi(configured: false),
      store: LocalLastfmStore(),
      keys: const LastfmKeyStore(),
      openBrowser: (url) async {
        opened.add(url);
        return true;
      },
    );
    try {
      await tester.runAsync(service.initialize);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: MornyeTheme.build(Brightness.light, coda: true),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: LastfmSettings(service: service),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('theirs'), findsNothing);
      await tester.tap(find.text('Connect Last.fm'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      final fields = find.byType(EditableText);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.first, 'my-key');
      await tester.enterText(fields.last, 'my-secret');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      // The queue's file is a real one.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(opened.single.host, 'www.last.fm');
      expect(opened.single.queryParameters['api_key'], 'my-key');
      expect(find.text('Finish connecting'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(service.close);
    }
  });
}
