import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/settings_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    messenger.setMockMethodCallHandler(secure, (call) async => null);
  });
  tearDownAll(() => messenger.setMockMethodCallHandler(secure, null));

  Future<String> tapAfter({
    required int? migration,
    required String tap,
  }) async {
    SharedPreferences.setMockInitialValues({
      'app_settings': jsonEncode(
        const AppSettings()
            .copyWith(isFirstLaunch: false, librarySongTap: tap)
            .toJson(),
      ),
      'settings_migration_version': ?migration,
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(settingsProvider.notifier).ensureLoaded();
    final preferences = await SharedPreferences.getInstance();
    // What is stored must agree with what the app holds.
    final stored =
        jsonDecode(preferences.getString('app_settings')!)
            as Map<String, dynamic>;
    expect(
      AppSettings.fromJson(stored).librarySongTap,
      container.read(settingsProvider).librarySongTap,
    );
    return container.read(settingsProvider).librarySongTap;
  }

  const details = AppSettings.librarySongTapDetails;
  const play = AppSettings.librarySongTapPlay;

  test('an install with the old default plays a song on a tap', () async {
    for (final migration in [15, 18]) {
      expect(
        await tapAfter(migration: migration, tap: details),
        play,
        reason: 'from migration $migration',
      );
    }
  });

  test('details chosen after the change stay', () async {
    expect(await tapAfter(migration: 19, tap: details), details);
  });
}
