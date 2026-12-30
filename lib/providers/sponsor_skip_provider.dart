import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/episode_part.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/media_skips.dart';
import 'package:mornye/services/podcasts/sponsor_segments.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_episodes.dart';
import 'package:mornye/utils/request_pace.dart';

/// Replaced in tests.
final sponsorSegmentsProvider = Provider<SponsorSegments>((ref) {
  final segments = SponsorSegments();
  ref.onDispose(segments.close);
  return segments;
});

/// Whether episodes can be told apart: SponsorBlock knows them by their
/// Spotify id, which takes a linked account to look up.
final episodePartsKnownProvider = Provider<bool>(
  (ref) => ref.watch(
    serviceLibraryProvider(
      LibraryService.spotify,
    ).select((state) => state.connected),
  ),
);

/// What the player jumps over in episodes; null while the listener wants to
/// hear all of them.
final episodeSkipsProvider = Provider<MediaSkipLoader?>((ref) {
  final on = ref.watch(settingsProvider.select((s) => s.podcastSkip));
  // The account is only read for those who use this.
  if (!on || !ref.watch(episodePartsKnownProvider)) return null;
  final chosen = ref.watch(
    settingsProvider.select((s) => s.podcastSkippedParts),
  );
  final parts = {
    for (final part in EpisodePart.values)
      if (chosen.contains(part.name)) part,
  };
  if (parts.isEmpty) return null;
  final segments = ref.watch(sponsorSegmentsProvider);
  final account = serviceLibraryProvider(LibraryService.spotify);
  final container = ref.container;
  return (media, length) async {
    try {
      return await segments.find(
        media,
        length: length,
        parts: parts,
        episodeId: ({required title, required show, required length}) =>
            container
                .read(account.notifier)
                .talk(
                  (client) => client is SpotifyEpisodes
                      ? (client as SpotifyEpisodes).findEpisode(
                          title: title,
                          show: show,
                          length: length,
                        )
                      : Future.value(),
                  web: _http(),
                ),
      );
    } on ServiceException {
      return null;
    }
  };
});

/// The episode plays meanwhile: a busy service is asked again later.
ServiceHttp _http() => ServiceHttp(
  pace: RequestPace(Duration.zero),
  wait: (time) => time > const Duration(seconds: 3)
      ? throw const ServiceException(ServiceProblem.busy)
      : Future<void>.delayed(time),
);
