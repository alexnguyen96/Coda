import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/app_icon_variant.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/providers/app_icon_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/services/app_icon_service.dart';
import 'package:mornye/utils/android_tv.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/seasonal_decoration.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('com.zarz.mornye/app_icon');

/// A fake platform side: remembers the chosen icon and every call.
class _Platform {
  _Platform({this.icon = 'brand'});

  String icon;
  final calls = <MethodCall>[];

  Map<String, Object?> get state => {
    'supported': true,
    'icon': icon,
    'applied': true,
  };

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'choose') icon = call.arguments as String;
      return state;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  List<String> get chosen => [
    for (final call in calls)
      if (call.method == 'choose') call.arguments as String,
  ];
}

Future<ProviderContainer> _container({
  Map<String, Object> prefs = const {},
  DynamicColors? dynamicColors,
  DateTime Function()? today,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final stored = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      initialThemeSettingsProvider.overrideWithValue(
        loadBootstrapThemeSettings(stored),
      ),
      initialDynamicColorsProvider.overrideWithValue(dynamicColors),
      appIconServiceProvider.overrideWithValue(AppIconService()),
      if (today != null) seasonalTodayProvider.overrideWith((ref) => today()),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Reads the provider, then lets its load and the platform calls finish.
Future<AppIconSettings> _settle(ProviderContainer container) async {
  container.listen(appIconProvider, (_, _) {});
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  return container.read(appIconProvider);
}

Color _hex(String value) => Color(int.parse('FF$value', radix: 16));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugDesktopPlatformOverride = null;
    debugAndroidTvOverride = null;
    AppIconService.debugReset();
  });

  group('the icon for a colour', () {
    test('each Material preset lands on its own icon', () {
      final expected = {
        0xFF1DB954: AppIconVariant.green,
        0xFF006E1C: AppIconVariant.green,
        0xFF6750A4: AppIconVariant.purple,
        0xFF0061A4: AppIconVariant.blue,
        0xFFBA1A1A: AppIconVariant.red,
        0xFF984061: AppIconVariant.pink,
        0xFF7D5260: AppIconVariant.pink,
        0xFF006874: AppIconVariant.teal,
      };
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(appIconForColor(Color(key)), value, reason: key.toHex());
      }
    });

    test('each Mornye accent has its own icon', () {
      expect({
        for (final accent in MornyeAccent.values) appIconForAccent(accent),
      }, hasLength(MornyeAccent.values.length));
      expect(appIconForAccent(MornyeAccent.teal), AppIconVariant.teal);
      expect(appIconForAccent(MornyeAccent.pink), AppIconVariant.pink);
      expect(appIconForAccent(MornyeAccent.red), AppIconVariant.red);
    });

    test('a custom colour takes the nearest hue, a grey the Ink icon', () {
      expect(appIconForColor(_hex('FB8C00')), AppIconVariant.orange);
      // A deep orange is nearer the red icon than the orange one.
      expect(appIconForColor(_hex('E65100')), AppIconVariant.red);
      expect(appIconForColor(_hex('1E88E5')), AppIconVariant.blue);
      expect(appIconForColor(_hex('8E24AA')), AppIconVariant.purple);
      expect(appIconForColor(_hex('00897B')), AppIconVariant.teal);
      expect(appIconForColor(_hex('757575')), AppIconVariant.ink);
      expect(appIconForColor(_hex('000000')), AppIconVariant.ink);
    });

    test('each icon is the nearest one to its own colour', () {
      for (final icon in AppIconVariant.values) {
        // The holiday icon wears the teal one's colors and is never matched.
        // Neither are those on white: greys take the Ink icon.
        expect(appIconForColor(icon.background), switch (icon) {
          AppIconVariant.holiday ||
          AppIconVariant.season => AppIconVariant.teal,
          AppIconVariant.brand ||
          AppIconVariant.light ||
          AppIconVariant.dark ||
          AppIconVariant.white => AppIconVariant.ink,
          _ => icon,
        }, reason: icon.id);
      }
    });

    test('the style decides which colour the icon follows', () {
      const purple = Color(0xFF6750A4);
      const material = ThemeSettings(
        style: AppThemeStyle.material,
        useDynamicColor: false,
        seedColorValue: 0xFF0061A4,
      );
      expect(matchingAppIcon(material), AppIconVariant.blue);
      expect(
        matchingAppIcon(material, dynamicPrimary: purple),
        AppIconVariant.blue,
      );
      final dynamic = material.copyWith(useDynamicColor: true);
      expect(
        matchingAppIcon(dynamic, dynamicPrimary: purple),
        AppIconVariant.purple,
      );
      // No wallpaper colours (Android 11 and older): the seed, as the theme.
      expect(matchingAppIcon(dynamic), AppIconVariant.blue);
      final mornye = dynamic.copyWith(
        style: AppThemeStyle.mornye,
        mornyeAccent: MornyeAccent.orange,
      );
      expect(
        matchingAppIcon(mornye, dynamicPrimary: purple),
        AppIconVariant.orange,
      );
      expect(
        matchingAppIcon(mornye.copyWith(style: AppThemeStyle.coda)),
        AppIconVariant.brand,
      );
    });

    test('an unknown or missing id is the brand icon', () {
      expect(AppIconVariant.fromId(null), AppIconVariant.brand);
      expect(AppIconVariant.fromId('neon'), AppIconVariant.brand);
      expect(AppIconVariant.fromId('pink'), AppIconVariant.pink);
    });
  });

  group('the artwork', () {
    test('Android draws each icon in the same two colours', () {
      final xml = File(
        'android/app/src/main/res/values/app_icon_colors.xml',
      ).readAsStringSync();
      String color(String name) => RegExp(
        '<color name="$name">#([0-9A-F]{6})</color>',
      ).firstMatch(xml)!.group(1)!;
      for (final icon in AppIconVariant.values) {
        if (icon.manyColors ||
            icon == AppIconVariant.holiday ||
            icon == AppIconVariant.season) {
          continue;
        }
        expect(
          _hex(color('app_icon_${icon.id}_background')),
          icon.background,
          reason: icon.id,
        );
        expect(
          _hex(color('app_icon_${icon.id}_mark')),
          icon.mark,
          reason: icon.id,
        );
      }
      // Coda's own is a picture.
      final brand = File(
        'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml',
      ).readAsStringSync();
      expect(brand, contains('@drawable/ic_launcher_background'));
    });

    testWidgets('iOS has one icon set per colour, drawn in its colours', (
      tester,
    ) async {
      final project = File(
        'ios/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      final names = AppIconVariant.values.map(_iconSet).join(' ');
      expect(
        'ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = "$names";'.allMatches(
          project,
        ),
        hasLength(3),
      );
      for (final icon in AppIconVariant.values) {
        // Pictures in many colors.
        if (icon.manyColors ||
            icon == AppIconVariant.dark ||
            icon == AppIconVariant.season) {
          continue;
        }
        final name = _iconSet(icon);
        final bytes = File(
          'ios/Runner/Assets.xcassets/$name.appiconset/$name.png',
        ).readAsBytesSync();
        final pixels = await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(bytes);
          final image = (await codec.getNextFrame()).image;
          final data = await image.toByteData();
          final width = image.width;
          image.dispose();
          return (data!, width);
        });
        final (data, width) = pixels!;
        Color at(int x, int y) {
          final i = (y * width + x) * 4;
          return Color.fromARGB(
            255,
            data.getUint8(i),
            data.getUint8(i + 1),
            data.getUint8(i + 2),
          );
        }

        expect(at(8, 8), icon.background, reason: name);
        expect(width, 1024, reason: name);
        // The mark sits in the middle; its centre line crosses it.
        final marked = [
          for (var y = 0; y < width; y += 4) at(width ~/ 2, y),
        ].where((color) => color == icon.mark);
        expect(marked, isNotEmpty, reason: name);
      }
    });
  });

  group('an iPhone icon', () {
    const catalog = 'ios/Runner/Assets.xcassets';

    /// The files of an icon set by look: light, dark and tinted.
    Map<String, File> looks(String name) {
      final folder = '$catalog/$name.appiconset';
      final json =
          jsonDecode(File('$folder/Contents.json').readAsStringSync())
              as Map<String, dynamic>;
      return {
        for (final image
            in (json['images'] as List).cast<Map<String, dynamic>>())
          ((image['appearances'] as List?)
                      ?.cast<Map<String, dynamic>>()
                      .single['value']
                  as String?) ??
              'light': File(
            '$folder/${image['filename']}',
          ),
      };
    }

    test('has a set of its own that the app asks for by name', () {
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      for (final icon in AppIconVariant.values) {
        expect(swift, contains('"${icon.id}": "${_iconSet(icon)}",'));
      }
      // Never the primary one, which iOS does not always go back to.
      expect(swift, isNot(contains('setAlternateIconName(nil')));
    });

    test('changes with dark mode only where it is Adaptive', () {
      for (final icon in AppIconVariant.values) {
        final files = looks(_iconSet(icon));
        final adaptive =
            icon == AppIconVariant.brand || icon == AppIconVariant.season;
        expect(
          files['dark']!.path == files['light']!.path,
          !adaptive,
          reason: icon.id,
        );
        for (final file in files.values) {
          expect(file.existsSync(), isTrue, reason: file.path);
        }
      }
    });

    test('is the same as a new install has where it is Adaptive', () {
      final first = looks('AppIcon');
      final adaptive = looks(_iconSet(AppIconVariant.brand));
      expect(adaptive.keys, first.keys);
      for (final look in first.keys) {
        expect(
          adaptive[look]!.readAsBytesSync(),
          first[look]!.readAsBytesSync(),
          reason: look,
        );
      }
      final light = looks(_iconSet(AppIconVariant.light))['light']!;
      expect(light.readAsBytesSync(), first['light']!.readAsBytesSync());
      final dark = looks(_iconSet(AppIconVariant.dark))['light']!;
      expect(dark.readAsBytesSync(), first['dark']!.readAsBytesSync());
    });
  });

  group('the setting', () {
    test('stays the brand icon without stored values', () async {
      final platform = _Platform()..install();
      final container = await _container();
      final settings = await _settle(container);
      expect(settings, const AppIconSettings());
      expect(platform.chosen, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(kAppIconKey), isFalse);
    });

    test('picking an icon stores it and asks the platform each time', () async {
      final platform = _Platform()..install();
      final container = await _container();
      await _settle(container);
      await container
          .read(appIconProvider.notifier)
          .choose(AppIconVariant.purple);
      await container
          .read(appIconProvider.notifier)
          .choose(AppIconVariant.purple);
      expect(platform.chosen, ['purple', 'purple']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kAppIconKey), 'purple');
      expect(prefs.getBool(kAppIconMatchColorKey), isFalse);
    });

    test('a stored choice the platform lost is asked for again', () async {
      final platform = _Platform()..install();
      final container = await _container(prefs: {kAppIconKey: 'red'});
      final settings = await _settle(container);
      expect(settings.icon, AppIconVariant.red);
      expect(platform.chosen, ['red']);
    });

    test('matching follows the colour and stops on a pick', () async {
      final platform = _Platform()..install();
      final container = await _container(
        prefs: {kUseDynamicColorKey: false, kSeedColorKey: 0xFF0061A4},
      );
      await _settle(container);
      final notifier = container.read(appIconProvider.notifier);
      await notifier.setMatchAppColor(true);
      expect(container.read(appIconProvider).icon, AppIconVariant.blue);
      await container
          .read(themeProvider.notifier)
          .setSeedColor(const Color(0xFFBA1A1A));
      await _settle(container);
      expect(container.read(appIconProvider).icon, AppIconVariant.red);
      await notifier.choose(AppIconVariant.ink);
      expect(container.read(appIconProvider).matchAppColor, isFalse);
      await container
          .read(themeProvider.notifier)
          .setSeedColor(const Color(0xFF6750A4));
      await _settle(container);
      expect(container.read(appIconProvider).icon, AppIconVariant.ink);
      expect(platform.chosen, ['blue', 'red', 'ink']);
    });

    test('matching reads the wallpaper colours when they are on', () async {
      final platform = _Platform()..install();
      final colors = DynamicColors.request();
      await colors.settle(const Duration(milliseconds: 50));
      final container = await _container(
        prefs: {kAppIconMatchColorKey: true, kAppIconKey: 'brand'},
        dynamicColors: colors,
      );
      final settings = await _settle(container);
      // The test host has no wallpaper colours: the seed colour decides.
      expect(settings.icon, appIconForColor(const Color(kDefaultSeedColor)));
      expect(platform.chosen, [settings.icon.id]);
    });

    test('the Mornye style follows its accent', () async {
      final platform = _Platform()..install();
      final container = await _container(
        prefs: {
          kThemeStyleKey: 'mornye',
          kMornyeAccentKey: 'pink',
          kAppIconMatchColorKey: true,
        },
      );
      final settings = await _settle(container);
      expect(settings.icon, AppIconVariant.pink);
      expect(platform.chosen, ['pink']);
    });
  });

  group('the holiday icon', () {
    const christmas = AppIconVariant.season;
    final season = DateTime(2026, 12, 23);
    final after = DateTime(2027);

    test('comes and goes with the snow while no icon is chosen', () async {
      final platform = _Platform()..install();
      var today = DateTime(2026, 12, 14);
      final container = await _container(today: () => today);
      expect((await _settle(container)).icon, AppIconVariant.brand);
      today = DateTime(2026, 12, 15);
      container.invalidate(seasonalTodayProvider);
      expect((await _settle(container)).icon, christmas);
      today = after;
      container.invalidate(seasonalTodayProvider);
      expect((await _settle(container)).icon, AppIconVariant.brand);
      expect(platform.chosen, ['season', 'brand']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(kAppIconKey), isFalse);
    });

    test('a first start after the season brings the usual one back', () async {
      final platform = _Platform(icon: 'season')..install();
      final container = await _container(today: () => after);
      expect((await _settle(container)).icon, AppIconVariant.brand);
      expect(platform.chosen, ['brand']);
    });

    test('goes when the snow is switched off', () async {
      final platform = _Platform()..install();
      final container = await _container(today: () => season);
      expect((await _settle(container)).icon, christmas);
      container.read(settingsProvider.notifier).setSeasonalDecoration(false);
      expect((await _settle(container)).icon, AppIconVariant.brand);
      expect(platform.chosen, ['season', 'brand']);
    });

    test('leaves a chosen or matched icon alone', () async {
      final platform = _Platform(icon: 'purple')..install();
      final picked = await _container(
        prefs: {kAppIconKey: 'purple'},
        today: () => season,
      );
      expect((await _settle(picked)).icon, AppIconVariant.purple);
      expect(platform.chosen, isEmpty);
      final matched = await _container(
        prefs: {
          kAppIconMatchColorKey: true,
          kUseDynamicColorKey: false,
          kSeedColorKey: 0xFFBA1A1A,
        },
        today: () => season,
      );
      expect((await _settle(matched)).icon, AppIconVariant.red);
      expect(platform.chosen, ['red']);
    });

    test('a pick stays as it is, the Christmas one too', () async {
      final platform = _Platform()..install();
      var today = season;
      final container = await _container(today: () => today);
      expect((await _settle(container)).icon, AppIconVariant.season);
      final notifier = container.read(appIconProvider.notifier);
      for (final icon in [
        AppIconVariant.light,
        AppIconVariant.dark,
        AppIconVariant.holiday,
      ]) {
        await notifier.choose(icon);
        for (final day in [after, season]) {
          today = day;
          container.invalidate(seasonalTodayProvider);
          final settings = await _settle(container);
          expect(settings.icon, icon);
          expect(settings.choice, icon);
        }
      }
      expect(platform.chosen, ['season', 'light', 'dark', 'holiday']);
    });

    test('Adaptive can be picked again, in the season and out of it', () async {
      final platform = _Platform(icon: 'teal')..install();
      var today = season;
      final container = await _container(
        prefs: {kAppIconKey: 'teal'},
        today: () => today,
      );
      await _settle(container);
      final notifier = container.read(appIconProvider.notifier);
      await notifier.choose(AppIconVariant.brand);
      expect(container.read(appIconProvider).choice, AppIconVariant.brand);
      today = after;
      container.invalidate(seasonalTodayProvider);
      expect((await _settle(container)).icon, AppIconVariant.brand);
      // Once more, for a home screen that did not follow.
      await notifier.choose(AppIconVariant.brand);
      expect(platform.chosen, ['season', 'brand', 'brand']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kAppIconKey), 'brand');
    });

    test('Adaptive joins it on an iPhone and in every style', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final style in AppThemeStyle.values) {
        final platform = _Platform()..install();
        final container = await _container(
          prefs: {kThemeStyleKey: style.name},
          today: () => season,
        );
        final settings = await _settle(container);
        expect(settings.icon, AppIconVariant.season, reason: style.name);
        expect(settings.choice, AppIconVariant.brand);
        expect(platform.chosen, ['season']);
      }
    });
  });

  group('the channel', () {
    test('reads the platform state', () async {
      _Platform(icon: 'green').install();
      final state = await AppIconService().state();
      expect(state.supported, isTrue);
      expect(state.icon, AppIconVariant.green);
      expect(state.applied, isTrue);
    });

    test('asks nothing on a computer or a TV', () async {
      final platform = _Platform()..install();
      debugDesktopPlatformOverride = true;
      expect(
        (await AppIconService().choose(AppIconVariant.red)).supported,
        isFalse,
      );
      debugDesktopPlatformOverride = false;
      debugAndroidTvOverride = true;
      expect((await AppIconService().state()).supported, isFalse);
      expect(platform.calls, isEmpty);
    });

    test('a missing platform side means no choice', () async {
      expect((await AppIconService().state()).supported, isFalse);
    });

    test('Android tells when its splash screen goes', () async {
      final service = AppIconService();
      var shown = false;
      unawaited(service.openingShown.then((_) => shown = true));
      for (final method in ['taskRemovalAhead', 'openingShown']) {
        await pumpEventQueue();
        expect(shown, isFalse);
        // The second one comes with a new window of the same app.
        for (var i = 0; i < 2; i++) {
          await TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .handlePlatformMessage(
                _channel.name,
                _channel.codec.encodeMethodCall(MethodCall(method)),
                (_) {},
              );
        }
      }
      await pumpEventQueue();
      expect(shown, isTrue);
    });

    test(
      'a task removal right after an icon switch is not the person',
      () async {
        AppIconService();
        var now = DateTime(2026, 12, 20, 9);
        AppIconService.debugNow = () => now;
        expect(AppIconService.taskRemovalFromIconChange(), isFalse);
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              _channel.name,
              _channel.codec.encodeMethodCall(
                const MethodCall('taskRemovalAhead'),
              ),
              (_) {},
            );
        expect(AppIconService.taskRemovalFromIconChange(), isTrue);
        now = now.add(const Duration(seconds: 11));
        expect(AppIconService.taskRemovalFromIconChange(), isFalse);
      },
    );
  });
}

/// The icon set of the iPhone app.
String _iconSet(AppIconVariant icon) => icon == AppIconVariant.brand
    ? 'AppIconAdaptive'
    : 'AppIcon${_capitalized(icon.id)}';

String _capitalized(String id) => id[0].toUpperCase() + id.substring(1);

extension on int {
  String toHex() => toRadixString(16).toUpperCase();
}
