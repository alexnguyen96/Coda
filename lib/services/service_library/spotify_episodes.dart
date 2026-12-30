import 'package:mornye/services/podcasts/sponsor_segments.dart'
    show SponsorSegments;
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/utils/song_titles.dart';

/// Finds podcast episodes at Spotify.
abstract interface class SpotifyEpisodes {
  /// The id of the episode called [title] of [show] that plays for [length],
  /// as another cut of it has its parts elsewhere; null when there is none.
  Future<String?> findEpisode({
    required String title,
    required String show,
    required Duration length,
  });
}

/// The question [spotifyEpisodeIn] reads the answer of.
Uri spotifyEpisodeSearch(String title, String show) =>
    Uri.https('api.spotify.com', '/v1/search', {
      'q': '$title $show'.trim(),
      'type': 'episode',
      'limit': '10',
      'market': 'from_token',
    });

/// The episode called [title] that plays for [length] in [answer].
String? spotifyEpisodeIn(
  Map<String, dynamic> answer, {
  required String title,
  required Duration length,
}) {
  final name = nameWords(title);
  if (name.isEmpty) return null;
  final found = serviceRows(switch (answer['episodes']) {
    {'items': final List<dynamic> items} => items,
    _ => null,
  });
  for (final episode in found) {
    if (episode
        case {
          'id': final String id,
          'name': final String called,
          'duration_ms': final int milliseconds,
        }
        when nameWords(called) == name &&
            (length - Duration(milliseconds: milliseconds)).abs() <=
                SponsorSegments.tolerance) {
      return id;
    }
  }
  return null;
}
