import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/friend_listen.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/friend_listens_provider.dart';
import 'package:mornye/screens/friends_screen.dart';
import 'package:mornye/theme/mornye_theme.dart';

FriendListen _friend(String name, Duration ago) => FriendListen(
  id: name,
  name: name,
  at: DateTime.now().subtract(ago),
  from: 'Mix',
  song: Track(
    id: 'song-$name',
    name: 'Song of $name',
    artistName: 'Ann',
    albumName: '',
    duration: 0,
  ),
);

void main() {
  Widget page(List<FriendListen> friends) => ProviderScope(
    retry: (_, _) => null,
    overrides: [friendListensProvider.overrideWith((ref) async => friends)],
    child: MaterialApp(
      theme: MornyeTheme.build(Brightness.dark),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const FriendsScreen(),
    ),
  );

  testWidgets('the page tells who plays what, from where and when', (
    tester,
  ) async {
    await tester.pumpWidget(
      page([
        _friend('Bo', const Duration(minutes: 3)),
        _friend('Cy', const Duration(hours: 3)),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bo'), findsOneWidget);
    expect(find.text('Song of Bo · Ann\nPlaying now · Mix'), findsOneWidget);
    expect(find.text('Song of Cy · Ann\n3 hours ago · Mix'), findsOneWidget);
  });

  testWidgets('the page says when nobody shares anything', (tester) async {
    await tester.pumpWidget(page(const []));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nobody you follow shares'), findsOneWidget);
  });

  test('friends are read again after a while, and a failure keeps them', () {
    fakeAsync((time) {
      var reads = 0;
      var fails = false;
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          friendListensSourceProvider.overrideWithValue(() async {
            reads++;
            if (fails) throw StateError('no');
            return [_friend('Bo', Duration.zero)];
          }),
        ],
      );
      final listening = container.listen(friendListensProvider, (_, _) {});
      time.flushMicrotasks();
      expect(listening.read().value, hasLength(1));
      fails = true;
      time.elapse(const Duration(minutes: 6));
      expect(reads, 2);
      expect(listening.read().value, hasLength(1));
      container.dispose();
      time.elapse(const Duration(minutes: 20));
      expect(reads, 2);
    });
  });
}
