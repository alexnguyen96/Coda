import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/screens/extension_page_screen.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/extension_blocks.dart';
import 'package:mornye/widgets/extension_web_view.dart';

const _extension = Extension(
  id: 'example-a',
  name: 'example-a',
  displayName: 'Example',
  version: '1.0.0',
  description: '',
  enabled: true,
  status: 'loaded',
  permissions: ['network:img.example.invalid'],
  capabilities: {
    'surfaces': ['home', 'search', 'menu', 'song'],
    'page': true,
    'webSignIn': true,
  },
);

class _Extensions extends ExtensionNotifier {
  @override
  ExtensionState build() => const ExtensionState(extensions: [_extension]);
}

class _Controller extends MusicPlayerController {}

/// What the app asked and the native web views that were made.
class _World {
  final asked = <(String, List<Object?>)>[];
  final views = <_View>[];
  Object? Function(String hook, List<Object?> arguments) answer = (_, _) =>
      null;

  Widget app(Widget home) => ProviderScope(
    retry: (_, _) => null,
    overrides: [
      extensionProvider.overrideWith(_Extensions.new),
      musicPlayerControllerProvider.overrideWithValue(_Controller()),
      playbackPlayingProvider.overrideWithValue(false),
      askExtensionProvider.overrideWithValue((id, hook, arguments) async {
        asked.add((hook, arguments));
        return answer(hook, arguments);
      }),
      extensionWebViewProvider.overrideWithValue(({
        required callback,
        required onCreated,
      }) {
        return _Native(this, callback, onCreated);
      }),
    ],
    child: MaterialApp(
      theme: MornyeTheme.build(Brightness.dark),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
  );
}

class _View {
  _View(this.channel, this.callback);

  final MethodChannel channel;
  final String? callback;
  final calls = <MethodCall>[];

  Future<void> says(WidgetTester tester, String event, [String? value]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(event, value)),
      (_) {},
    );
    await tester.pumpAndSettle();
  }
}

class _Native extends StatefulWidget {
  const _Native(this.world, this.callback, this.onCreated);

  final _World world;
  final String? callback;
  final ValueChanged<MethodChannel> onCreated;

  @override
  State<_Native> createState() => _NativeState();
}

class _NativeState extends State<_Native> {
  @override
  void initState() {
    super.initState();
    final channel = MethodChannel('test/web/${widget.world.views.length}');
    final view = _View(channel, widget.callback);
    widget.world.views.add(view);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          view.calls.add(call);
          return null;
        });
    widget.onCreated(channel);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

final _subject = extensionSubject(kind: 'track', name: 'One', artists: 'Ann');

/// A page with a button that opens the menu of a song.
Widget _menuPage() => Scaffold(
  body: Builder(
    builder: (context) => TextButton(
      onPressed: () => showExtensionMenu(context, _subject),
      child: const Text('Menu'),
    ),
  ),
);

void main() {
  testWidgets('Home shows blocks, and a tap brings new ones', (tester) async {
    final world = _World();
    var count = 1;
    world.answer = (hook, arguments) {
      if (hook == 'tap') {
        count++;
        return {
          'refresh': ['home'],
          'message': 'Counted',
        };
      }
      return [
        {'type': 'text', 'text': 'Count $count'},
        {'type': 'button', 'label': 'More', 'action': 'more'},
      ];
    };
    await tester.pumpWidget(
      world.app(
        const Scaffold(
          body: SingleChildScrollView(
            child: ExtensionBlocks(surface: ExtensionSurface.home),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('From Example'), findsOneWidget);
    expect(find.text('Count 1'), findsOneWidget);
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Count 2'), findsOneWidget);
    expect(find.text('Example: Counted'), findsOneWidget);
    expect(world.asked.map((it) => it.$1), ['blocks', 'tap', 'blocks']);
    expect(world.asked[1].$2, ['more', 'home', <String, Object?>{}]);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an extension that fails takes no room', (tester) async {
    final world = _World()..answer = (_, _) => throw StateError('broken');
    await tester.pumpWidget(
      world.app(
        const Scaffold(
          body: Column(
            children: [ExtensionBlocks(surface: ExtensionSurface.home)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(ExtensionBlocks)).height, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a song menu asks for the menu and the song', (tester) async {
    final world = _World()
      ..answer = (hook, arguments) => switch ((hook, arguments.first)) {
        ('blocks', 'menu') => {
          'type': 'button',
          'label': 'Find it',
          'action': 'find',
        },
        ('blocks', 'song') => {'type': 'text', 'text': 'From 1999'},
        _ => {'message': 'Looking'},
      };
    await tester.pumpWidget(world.app(_menuPage()));
    await tester.tap(find.text('Menu'));
    await tester.pumpAndSettle();
    expect(find.text('One · Ann'), findsOneWidget);
    expect(find.text('From 1999'), findsOneWidget);
    await tester.tap(find.text('Find it'));
    await tester.pumpAndSettle();
    // The sheet closed, with the message over the page.
    expect(find.text('From 1999'), findsNothing);
    expect(find.text('Example: Looking'), findsOneWidget);
    expect(world.asked.last.$2, ['find', 'menu', _subject]);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a song menu says when there is nothing', (tester) async {
    await tester.pumpWidget(_World().app(_menuPage()));
    await tester.tap(find.text('Menu'));
    await tester.pumpAndSettle();
    expect(find.text('Your extensions have nothing for this.'), findsOneWidget);
  });

  testWidgets('a page talks with its extension only', (tester) async {
    final world = _World()
      ..answer = (hook, arguments) => switch (hook) {
        'page' => {'title': 'My page', 'html': '<p id="x">Hi</p>'},
        'message' => {
          'post': {'got': arguments.single},
        },
        _ => null,
      };
    await tester.pumpWidget(
      world.app(const ExtensionPageScreen(extension: _extension)),
    );
    await tester.pumpAndSettle();
    expect(find.text('My page'), findsOneWidget);
    final view = world.views.single;
    expect(view.callback, isNull);
    expect(view.calls.single.method, 'show');
    expect(
      view.calls.single.arguments,
      allOf(
        contains('<p id="x">Hi</p>'),
        contains('https://img.example.invalid'),
      ),
    );
    await view.says(tester, 'message', '{"n":1}');
    expect(world.asked.last.$1, 'message');
    expect(world.asked.last.$2, [
      {'n': 1},
    ]);
    expect(view.calls.last.method, 'tell');
    expect(view.calls.last.arguments, '{"got":{"n":1}}');

    // What is no message, or a book of one, is dropped.
    final before = world.asked.length;
    await view.says(tester, 'message', '{');
    await view.says(tester, 'message', '"${'x' * 70000}"');
    expect(world.asked, hasLength(before));

    await view.says(tester, 'failed');
    expect(find.text('This page could not be shown.'), findsWidgets);
  });

  testWidgets('a page that is none can be tried again', (tester) async {
    final world = _World();
    await tester.pumpWidget(
      world.app(const ExtensionPageScreen(extension: _extension)),
    );
    await tester.pumpAndSettle();
    expect(world.views, isEmpty);
    world.answer = (_, _) => '<p>Now</p>';
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(world.views.single.calls.single.arguments, contains('<p>Now</p>'));
  });

  testWidgets('a sign-in ends at its callback', (tester) async {
    final world = _World()
      ..answer = (hook, arguments) => switch (hook) {
        'blocks' when arguments.first == 'menu' => {
          'type': 'button',
          'label': 'Sign in',
          'action': 'in',
        },
        // A second sign-in right after the first is not opened.
        'tap' || 'signIn' => {
          'message': hook,
          'sign_in': {
            'url': 'https://login.example.invalid/start',
            'callback': 'example://done',
          },
        },
        _ => null,
      };
    await tester.pumpWidget(world.app(_menuPage()));
    await tester.tap(find.text('Menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    final view = world.views.single;
    expect(view.callback, 'example://done');
    expect(view.calls.single.method, 'open');
    expect(find.text('login.example.invalid'), findsOneWidget);
    expect(find.textContaining('Example opened this website'), findsOneWidget);
    await view.says(tester, 'address', 'https://id.example.invalid/password');
    expect(find.text('id.example.invalid'), findsOneWidget);
    await view.says(tester, 'callback', 'example://done?code=1');
    expect(world.asked.last.$1, 'signIn');
    expect(world.asked.last.$2, [
      {'url': 'example://done?code=1'},
    ]);
    expect(world.views, hasLength(1));
    expect(find.textContaining('opened this website'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('closing a sign-in is told too', (tester) async {
    final world = _World()
      ..answer = (hook, arguments) => switch (hook) {
        'page' => '<p>Hi</p>',
        'message' => {
          'sign_in': {
            'url': 'https://login.example.invalid/',
            'callback': 'https://app.example.invalid/done',
          },
        },
        _ => null,
      };
    await tester.pumpWidget(
      world.app(const ExtensionPageScreen(extension: _extension)),
    );
    await tester.pumpAndSettle();
    await world.views.single.says(tester, 'message', '1');
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(world.asked.last.$2, [
      {'error': 'closed'},
    ]);
  });
}
