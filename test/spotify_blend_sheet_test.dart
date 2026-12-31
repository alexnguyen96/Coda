import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/playlist_screen.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/utils/request_pace.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/service_copy_action.dart';
import 'package:mornye/widgets/spotify_blend_sheet.dart';
import 'package:mornye/widgets/spotify_scan_sheet.dart';

import 'support/coda_app.dart';

const _spotify = LibraryService.spotify;
const _blend = '0000000000000000000005';
const _link = 'https://open.spotify.com/blend/invitation/abcdef1234';

/// What a request is answered with: a map as JSON, bytes, or a status.
typedef _Answer = Object? Function(String request);

class _Account extends ServiceLibraryNotifier {
  _Account(super.service, this._web);

  final ServiceHttp Function() _web;
  final calls = <String>[];

  @override
  ServiceLibraryState build() => ServiceLibraryState(
    loaded: true,
    user: 'ann',
    playsSongs: true,
    library: service != _spotify
        ? ServiceLibrary.empty
        : const ServiceLibrary(
            playlists: [
              ServicePlaylist(id: _blend, name: 'Ann + Bob', blend: true),
              ServicePlaylist(id: '0000000000000000000006', name: 'Theirs'),
            ],
          ),
  );

  @override
  Future<T> talk<T>(
    Future<T> Function(ServiceClient client) use, {
    ServiceHttp? web,
  }) => use(
    SpotifyLibraryClient(
      SpotifyPass(
        SpotifySession(
          clientId: spotifyDesktopApp,
          access: 'access',
          refresh: 'refresh',
          expires: DateTime(2100),
          user: 'ann',
          device: 'device',
        ),
        onSession: (_) async {},
      ),
      web: _web(),
    ),
  );

  @override
  Future<void> sync() async => calls.add('sync');

  @override
  Future<void> reread(String id) async => calls.add('reread $id');
}

/// A picture of one point.
final _picture = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
  'WjR9awAAAABJRU5ErkJggg==',
);

void main() {
  setUpCoda();
  final asked = <String>[];
  final shared = <Map<Object?, Object?>>[];
  late _Answer answer;
  late _Account account;

  setUp(() {
    asked.clear();
    shared.clear();
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final folder = Directory.systemTemp.createTempSync('coda-blend-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(paths, (_) async => folder.path)
          ..setMockMethodCallHandler(share, (call) async {
            shared.add(call.arguments as Map<Object?, Object?>);
            return 'dev.fluttercommunity.plus/share/success';
          });
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(paths, null)
        ..setMockMethodCallHandler(share, null);
      folder.deleteSync(recursive: true);
    });
  });

  ServiceHttp web() => ServiceHttp(
    pace: RequestPace(Duration.zero),
    wait: (_) async {},
    client: MockClient((request) async {
      if (request.url.host == 'clienttoken.spotify.com') {
        return http.Response('', 400);
      }
      final line = '${request.method} ${request.url.path} ${request.body}'
          .trim();
      asked.add(line);
      return switch (answer(line)) {
        final int status => http.Response('', status),
        final Uint8List picture => http.Response.bytes(picture, 200),
        final Object json => http.Response(jsonEncode(json), 200),
        null => http.Response('', 404),
      };
    }),
  );

  /// Shows a button that calls [use].
  Future<void> pump(
    WidgetTester tester,
    void Function(BuildContext context, WidgetRef ref) use,
  ) async {
    await pumpCoda(
      tester,
      home: Consumer(
        builder: (context, ref, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => use(context, ref),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      overrides: [
        for (final service in LibraryService.values)
          serviceLibraryProvider(service).overrideWith(() {
            final one = _Account(service, web);
            return service == _spotify ? account = one : one;
          }),
        serviceHttpProvider.overrideWithValue(web),
      ],
    );
    await tester.tap(find.text('open'));
    await settleCoda(tester);
  }

  Future<void> tap(WidgetTester tester, Finder found) async {
    await tester.ensureVisible(found);
    await settleCoda(tester);
    await tester.tap(found);
    await settleCoda(tester);
  }

  testWidgets('someone is invited with a link', (tester) async {
    answer = (_) => {'invite': _link};
    await pump(tester, (context, _) => showSpotifyBlend(context));
    await tap(tester, find.text('Invite Someone'));
    expect(asked, ['POST /blend-invitation/v1/generate']);
    expect(shared.single['text'], _link);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an invitation is looked at, taken, and opens the playlist', (
    tester,
  ) async {
    answer = (request) => switch (request.split(' ')) {
      ['GET', final path] when path.endsWith('view-invitation/abcdef1234') => {
        'page_type': 'READY_TO_JOIN_EMPTY_BLEND',
        'title': 'Join Bob',
        'subtitle': 'Mix your music',
        'recipient': {'name': 'Bob'},
      },
      ['PUT', ...] => {'playlist_uri': 'spotify:playlist:$_blend'},
      _ => null,
    };
    await pump(tester, (context, _) => showSpotifyBlend(context));
    // Another link is told apart before anyone is asked.
    await tester.enterText(find.byType(EditableText), 'https://example.com/a');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settleCoda(tester);
    expect(
      find.text('This is not the link of a Blend invitation'),
      findsOneWidget,
    );
    expect(asked, isEmpty);

    await tester.enterText(find.byType(EditableText), _link);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settleCoda(tester);
    expect(find.text('Mix your music'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);

    await tap(tester, find.text('Join'));
    expect(asked, contains('PUT /blend-invitation/v2/join/abcdef1234'));
    expect(account.calls, ['sync']);
    expect(find.byType(PlaylistScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a link the person got opens at once', (tester) async {
    answer = (_) => {'page_type': 'SOMETHING_NEW'};
    await pump(
      tester,
      (context, _) => showSpotifyBlend(context, invitation: 'abcdef1234'),
    );
    expect(asked, ['GET /blend-invitation/v3/view-invitation/abcdef1234']);
    expect(find.text('This invitation does not work any more'), findsOneWidget);
    expect(find.text('Join'), findsNothing);
  });

  testWidgets('a Blend shows its people, and lets the person leave', (
    tester,
  ) async {
    answer = (request) => request.contains('get-invitation')
        ? {
            'members': [
              {'name': 'Ann'},
              {'username': 'bob'},
            ],
            'invitation_link': _link,
          }
        : request.contains('data-stories')
        ? {
            'intro_story': {
              'title1': {'text': 'Your match is 84%'},
            },
          }
        : request.startsWith('PUT')
        ? const <String, Object?>{}
        : null;
    late List<ContextMenuAction> actions;
    await pump(tester, (context, ref) {
      final others = servicePlaylistActions(
        context,
        ref,
        _spotify.localPlaylistId('0000000000000000000006'),
      );
      expect([for (final row in others) row.label], ['Spotify Code']);
      actions = servicePlaylistActions(
        context,
        ref,
        _spotify.localPlaylistId(_blend),
      );
    });
    expect(
      [for (final row in actions) row.label],
      ['Blend Members', 'Spotify Code', 'Rename at Spotify'],
    );
    actions.first.onSelected!();
    await settleCoda(tester);
    expect(find.text('Your match is 84%'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    await tap(tester, find.text('Invite Someone'));
    expect(shared.single['text'], _link);

    await tap(tester, find.text('Leave Blend'));
    await tap(tester, find.text('Leave Blend').last);
    expect(
      asked.last,
      'PUT /blend-invitation/v1/leave '
      '{"playlist_uri":"spotify:playlist:$_blend"}',
    );
    expect(account.calls, ['sync']);
    expect(find.text('bob'), findsNothing);

    actions.last.onSelected!();
    await settleCoda(tester);
    await tester.enterText(find.byType(EditableText), 'Us');
    await tap(tester, find.text('Save'));
    expect(asked.last, 'PUT /blend-writer/v1/rename/$_blend {"name":"Us"}');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Spotify Code is shown, tried again, and shared', (
    tester,
  ) async {
    answer = (_) => 500;
    await pump(
      tester,
      (context, _) => showSpotifyScan(
        context,
        uri: 'spotify:playlist:$_blend',
        name: 'Ann + Bob',
      ),
    );
    expect(asked, hasLength(2));
    expect(
      asked.first,
      'GET /uri/plain/png/000000/white/640/spotify:playlist:$_blend',
    );
    expect(find.byType(Image), findsNothing);

    answer = (_) => _picture;
    await tap(tester, find.byIcon(Icons.refresh));
    expect(find.byType(Image), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Share Picture'));
      for (var i = 0; i < 50 && shared.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(
      '${(shared.single['paths']! as List).single}',
      endsWith('spotify_code_$_blend.png'),
    );
    expect(tester.takeException(), isNull);
  });
}
