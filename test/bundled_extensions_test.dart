import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/services/bundled_extensions.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/widgets/included_extensions.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app's packages, as [entries] of id to checksum.
class _Assets extends CachingAssetBundle {
  _Assets(this.entries);

  Map<String, String> entries;

  @override
  Future<ByteData> load(String key) async {
    final name = key.split('/').last;
    final text = name == 'index.json'
        ? jsonEncode({
            'extensions': [
              for (final MapEntry(key: id, value: sha) in entries.entries)
                {
                  'id': id,
                  'name': 'Name $id',
                  'file': '$id.ext',
                  'sha256': sha,
                },
            ],
          })
        : 'package of $name';
    return ByteData.sublistView(utf8.encode(text));
  }
}

class _Backend {
  _Backend(this.assets, Directory folder) {
    bundled = BundledExtensions(
      assets: assets,
      temporary: () async => folder,
      install: (path) async {
        calls.add('install ${path.split('/').last}');
        contents.add(await File(path).readAsString());
        if (fails) throw StateError('damaged');
      },
      upgrade: (path) async {
        calls.add('upgrade ${path.split('/').last}');
        return newer;
      },
    );
  }

  final _Assets assets;
  final calls = <String>[];
  final contents = <String>[];
  bool fails = false;
  bool newer = true;
  late final BundledExtensions bundled;
}

class _Extensions extends ExtensionNotifier {
  int _refreshes = 0;

  @override
  ExtensionState build() => const ExtensionState(isInitialized: true);

  @override
  Future<void> refreshExtensions() async => _refreshes++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late _Backend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('bundled');
    backend = _Backend(_Assets({'second': 'b1', 'first': 'a1'}), folder);
  });
  tearDown(() => folder.deleteSync(recursive: true));

  test('a first start installs them all, in the order of the list', () async {
    final result = await backend.bundled.sync({'other'});
    expect(result.added, ['second', 'first']);
    expect(result.changed, isTrue);
    expect(backend.calls, ['install second.ext', 'install first.ext']);
    expect(backend.contents.first, 'package of second.ext');
    // No copy stays behind.
    expect(folder.listSync(), isEmpty);
  });

  test('the next starts do nothing, and removed ones stay away', () async {
    await backend.bundled.sync({});
    backend.calls.clear();
    for (final installed in [
      {'first', 'second'},
      {'first'},
    ]) {
      final result = await backend.bundled.sync(installed);
      expect(result.added, isEmpty);
      expect(result.changed, isFalse);
    }
    // Not even with a newer version of it.
    backend.assets.entries = {'second': 'b2', 'first': 'a1'};
    await backend.bundled.sync({'first'});
    expect(backend.calls, isEmpty);
  });

  test('a newer package updates the one that is installed', () async {
    await backend.bundled.sync({});
    backend
      ..calls.clear()
      ..assets.entries = {'second': 'b2', 'first': 'a1'};
    final result = await backend.bundled.sync({'first', 'second'});
    expect(backend.calls, ['upgrade second.ext']);
    expect(result.added, isEmpty);
    expect(result.changed, isTrue);
    await backend.bundled.sync({'first', 'second'});
    expect(backend.calls, hasLength(1));
  });

  test('one the person had already is left alone for good', () async {
    await backend.bundled.sync({'first'});
    expect(backend.calls, ['install second.ext']);
    backend.assets.entries = {'second': 'b1', 'first': 'a2'};
    await backend.bundled.sync({'first', 'second'});
    expect(backend.calls, hasLength(1));
  });

  test('what fails is tried again at the next start', () async {
    backend.fails = true;
    final result = await backend.bundled.sync({});
    expect(result.added, isEmpty);
    expect(result.changed, isFalse);
    expect(folder.listSync(), isEmpty);
    backend
      ..fails = false
      ..calls.clear();
    expect((await backend.bundled.sync({})).added, ['second', 'first']);
  });

  test('an unreadable list or note does not stop the start', () async {
    SharedPreferences.setMockInitialValues({
      BundledExtensions.preferenceKey: 'nonsense',
    });
    expect((await backend.bundled.sync({})).added, hasLength(2));
    final broken = BundledExtensions(
      assets: _Broken(),
      temporary: () async => folder,
    );
    expect((await broken.sync({})).changed, isFalse);
  });

  test('the app has packages that are readable', () async {
    final list = await BundledExtensions().list();
    expect(list, isNotEmpty);
    for (final extension in list) {
      final package = await rootBundle.load(
        '${BundledExtensions.directory}/${extension.file}',
      );
      expect(package.lengthInBytes, greaterThan(1000));
      expect(extension.name, isNotEmpty);
    }
  });

  testWidgets('the Extensions page brings back a removed one', (tester) async {
    final extensions = _Extensions();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bundledExtensionsProvider.overrideWithValue(backend.bundled),
          extensionProvider.overrideWith(() => extensions),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: IncludedExtensions()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Name first'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Name second'));
      while (extensions._refreshes == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump();
    expect(backend.calls, ['install second.ext']);
    expect(find.text(l10n.extensionsInstalledSuccess), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });
}

class _Broken extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) => throw StateError('gone');
}
