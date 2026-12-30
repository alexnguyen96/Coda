import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/library_collections.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/weekly_releases_provider.dart';
import 'package:mornye/services/notification_service.dart';
import 'package:mornye/services/release_notices.dart';
import 'package:mornye/services/weekly_releases.dart';

/// Posts the notice of new releases; replaced in tests.
final releaseNoticeProvider =
    Provider<Future<void> Function(List<WeeklyRelease> releases)>(
      (ref) => NotificationService().showNewReleases,
    );

/// Looks for new releases of the followed artists while the app is open. The
/// shell calls `checkAfterStartup()` and `checkOnResume()`.
final releaseNoticesProvider = Provider<ReleaseNotices>((ref) {
  final notices = ReleaseNotices(
    find: ({required again}) => _find(ref, again: again),
    wanted: () => ref.read(settingsProvider).outsideLook.releases,
    notify: (releases) => ref.read(releaseNoticeProvider)(releases),
  );
  ref.onDispose(notices.dispose);
  return notices;
});

Future<WeeklyReleaseFeed?> _find(Ref ref, {required bool again}) async {
  final known = Completer<List<CollectionArtistEntry>>();
  final artists = ref.listen(releaseArtistsProvider, (_, artists) {
    if (artists != null && !known.isCompleted) known.complete(artists);
  }, fireImmediately: true);
  try {
    if ((await known.future).isEmpty) return null;
    final releases = weeklyReleasesProvider(false);
    // Home may still hold what it found hours ago.
    if (again) ref.invalidate(releases);
    final feed = ref.listen(releases, (_, _) {});
    try {
      return await ref.read(releases.future);
    } finally {
      feed.close();
    }
  } finally {
    artists.close();
  }
}
