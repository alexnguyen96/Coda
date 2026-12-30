import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/services/collection_suggestions.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';

/// How many songs Autoplay chooses the next ones from.
const _asked = 25;

/// The songs an extension finds like one that streams, which stream as well:
/// what Autoplay goes on with after it. Empty when none knows any.
final similarSongsProvider =
    Provider<Future<List<PlayableMedia>> Function(PlayableMedia song)>((ref) {
      final container = ref.container;
      return (song) async {
        final track = streamedTrack(song);
        if (track == null) return const [];
        await container.read(extensionProvider.notifier).ensureInitialized();
        final source = collectionSuggestionSource(
          container.read(extensionProvider),
          [track],
        );
        if (source == null) return const [];
        final found = await loadCollectionSuggestions(
          tracks: [track],
          source: source,
          round: 0,
          limit: _asked,
          related: (extension, seeds, limit) =>
              PlatformBridge.getExtensionRelatedTracks(
                extension,
                seeds,
                limit: limit,
              ),
          search: (extension, query) =>
              PlatformBridge.searchTracksWithMetadataProvider(
                extension,
                query,
                limit: _asked,
              ),
        );
        return [
          for (final track in found.tracks)
            PlayableMedia.streamedFromTrack(track),
        ];
      };
    });
