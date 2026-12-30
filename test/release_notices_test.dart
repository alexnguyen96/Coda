import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/release_notices.dart';
import 'package:mornye/services/weekly_releases.dart';
import 'package:shared_preferences/shared_preferences.dart';

WeeklyRelease _release(
  String name,
  DateTime date, {
  String artist = 'Example Artist',
  String provider = 'example-a',
}) => WeeklyRelease(
  id: '$provider-$name',
  name: name,
  artist: artist,
  providerId: provider,
  date: date,
);

void main() {
  late DateTime now;
  late WeeklyReleaseFeed? found;
  late bool wanted;
  late List<bool> looks;
  late List<List<String>> told;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime(2026, 3, 20, 12);
    found = const WeeklyReleaseFeed([]);
    wanted = true;
    looks = [];
    told = [];
  });

  /// A new start of the app.
  ReleaseNotices start() {
    final notices = ReleaseNotices(
      find: ({required again}) async {
        looks.add(again);
        return found;
      },
      wanted: () => wanted,
      notify: (releases) async =>
          told.add([for (final release in releases) release.name]),
      clock: () => now,
    );
    addTearDown(notices.dispose);
    return notices;
  }

  test('the first look only learns what is out', () async {
    found = WeeklyReleaseFeed([_release('Old', DateTime(2026, 3, 19))]);
    await start().checkAfterStartup();
    expect(told, isEmpty);

    now = DateTime(2026, 3, 21, 9);
    found = WeeklyReleaseFeed([
      _release('New', DateTime(2026, 3, 21)),
      _release('Old', DateTime(2026, 3, 19)),
      _release('Later', DateTime(2026, 4, 2)),
    ]);
    await start().checkAfterStartup();
    expect(told, [
      ['New'],
    ]);
    await start().checkAfterStartup();
    expect(told, hasLength(1));

    // On its day the announced one is new.
    now = DateTime(2026, 4, 2, 9);
    await start().checkAfterStartup();
    expect(told.last, ['Later']);
  });

  test('a look that reaches nobody does not count as the first', () async {
    found = const WeeklyReleaseFeed([], unavailableArtists: ['Example Artist']);
    await start().checkAfterStartup();
    found = null;
    await start().checkAfterStartup();
    found = WeeklyReleaseFeed([_release('Old', DateTime(2026, 3, 19))]);
    await start().checkAfterStartup();
    expect(told, isEmpty);
  });

  test('one release is told once, whoever finds it', () async {
    await start().checkAfterStartup();
    found = WeeklyReleaseFeed([
      _release('Song', DateTime(2026, 3, 20)),
      _release('song ', DateTime(2026, 3, 20), provider: 'example-b'),
    ]);
    await start().checkAfterStartup();
    expect(told, [
      ['Song'],
    ]);
    found = WeeklyReleaseFeed([
      _release('Song', DateTime(2026, 3, 20), provider: 'example-c'),
    ]);
    await start().checkAfterStartup();
    expect(told, hasLength(1));
  });

  test('an artist followed later does not bring their old albums', () async {
    await start().checkAfterStartup();
    now = DateTime(2026, 3, 22);
    found = WeeklyReleaseFeed([
      _release('Three weeks old', DateTime(2026, 3, 1), artist: 'Another'),
    ]);
    await start().checkAfterStartup();
    expect(told, isEmpty);
  });

  test('after a long break it looks back to the last time', () async {
    await start().checkAfterStartup();
    now = DateTime(2026, 4, 8);
    found = WeeklyReleaseFeed([_release('Missed', DateTime(2026, 3, 23))]);
    await start().checkAfterStartup();
    expect(told, [
      ['Missed'],
    ]);
  });

  test('turned off it does not look, and starts anew when turned on', () async {
    await start().checkAfterStartup();
    wanted = false;
    looks.clear();
    await start().checkAfterStartup();
    expect(looks, isEmpty);
    wanted = true;
    found = WeeklyReleaseFeed([_release('Meanwhile', DateTime(2026, 3, 20))]);
    await start().checkAfterStartup();
    expect(told, isEmpty);
  });

  test('coming back looks again after six hours', () async {
    final notices = start();
    await notices.checkOnResume();
    expect(looks, isEmpty);
    await notices.checkAfterStartup();
    now = now.add(const Duration(hours: 5));
    await notices.checkOnResume();
    await notices.checkAfterStartup();
    expect(looks, [false]);
    now = now.add(const Duration(hours: 1));
    await notices.checkOnResume();
    expect(looks, [false, true]);
  });
}
