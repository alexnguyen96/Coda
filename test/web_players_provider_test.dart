import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/web_players_provider.dart';
import 'package:mornye/utils/stream_source.dart';

Extension _extension(String id, {bool enabled = true, bool player = true}) =>
    Extension(
      id: id,
      name: id,
      displayName: 'Shown $id',
      version: '1.0.0',
      description: '',
      enabled: enabled,
      status: 'loaded',
      permissions: const ['network:play.example.invalid'],
      capabilities: {if (player) 'webPlayer': true},
    );

class _Extensions extends ExtensionNotifier {
  @override
  ExtensionState build() => ExtensionState(
    extensions: [
      _extension('example-a'),
      _extension('example-b', enabled: false),
      _extension('example-c', player: false),
    ],
  );
}

void main() {
  test('extensions that are on bring their players', () async {
    final asked = <(String, String, List<Object?>)>[];
    final container = ProviderContainer(
      overrides: [
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        extensionProvider.overrideWith(_Extensions.new),
        askExtensionProvider.overrideWithValue((id, hook, arguments) async {
          asked.add((id, hook, arguments));
          return hook == 'player'
              ? {'address': 'https://play.example.invalid/', 'script': '1'}
              : (arguments.single! as Map)['name'] == 'Known'
              ? {'id': '7'}
              : null;
        }),
      ],
    );
    addTearDown(container.dispose);

    final player = container.read(webPlayerListProvider).single;
    expect(player.id, 'example-a');
    expect(player.about, "Shown example-a's own player");
    expect((await player.site()).rules.account, 'example-a');
    expect(
      await player.find((
        title: 'Known',
        artist: 'Ann',
        isrc: 'AABBC0000001',
        seconds: 200,
        source: streamSource(extensionId: 'example-c', trackId: '3'),
      )),
      '7',
    );
    expect(
      await player.find((
        title: 'Other',
        artist: 'Ann',
        isrc: '',
        seconds: 0,
        source: '/music/other.mp3',
      )),
      isNull,
    );
    expect(asked.map((call) => call.$3.firstOrNull), [
      null,
      {
        'name': 'Known',
        'artists': 'Ann',
        'isrc': 'AABBC0000001',
        'duration_ms': 200000,
        'id': '3',
        'provider_id': 'example-c',
      },
      {'name': 'Other', 'artists': 'Ann'},
    ]);
  });
}
