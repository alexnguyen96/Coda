import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/library_song_reads.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/weekly_releases.dart';
import 'package:mornye/utils/provider_resource_ids.dart';

const homeReleaseDays = 30;
const _homeReleaseLimit = 20;

/// How many of the Library's artists are looked up.
const libraryReleaseArtists = 25;

/// The rows of the Library's artist list; replaced in tests.
final libraryArtistRowsProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>(
      (ref) => LibraryDatabase.instance.getQueueArtistPage(
        QueueLibraryDbQuery(
          limit: 1 << 20,
          includeLocal: watchLibrarySongs(ref),
        ),
      ),
    );

/// The artists the Library has the most songs of, whose releases are looked
/// for where no artist can be a favorite. They have no catalog of their own:
/// the check finds each by name.
final _libraryArtistsProvider =
    FutureProvider.autoDispose<List<CollectionArtistEntry>>(
      (ref) async => followedLibraryArtists(
        await ref.watch(libraryArtistRowsProvider.future),
      ),
    );

/// The [libraryReleaseArtists] with the most songs among [rows] of the
/// Library's artist list, without names that stand for nobody.
List<CollectionArtistEntry> followedLibraryArtists(
  List<Map<String, dynamic>> rows,
) {
  int songs(Map<String, dynamic> row) =>
      (row['track_count'] as num? ?? 0).toInt();
  final named = [
    for (final row in rows)
      if (!_nobody.contains('${row['artist_name'] ?? ''}'.trim().toLowerCase()))
        row,
  ]..sort((a, b) => songs(b).compareTo(songs(a)));
  return [
    for (final row in named.take(libraryReleaseArtists))
      CollectionArtistEntry(
        key: 'library:${row['artist_key'] ?? row['artist_name']}',
        artistId: '',
        providerId: null,
        name: '${row['artist_name']}'.trim(),
        addedAt: DateTime.fromMillisecondsSinceEpoch(0),
      ),
  ];
}

const _nobody = {'', 'unknown', 'unknown artist', 'various artists', 'various'};

/// Whose releases are looked for: the favorite artists, or the Library's in
/// a look without favorites. Null until they are read.
final releaseArtistsProvider =
    Provider.autoDispose<List<CollectionArtistEntry>?>((ref) {
      if (ref.watch(loveControlsProvider)) {
        return ref.watch(
          libraryCollectionsProvider.select(
            (s) => s.isLoaded ? s.favoriteArtists : null,
          ),
        );
      }
      // A song more or less changes the Library, seldom its first artists.
      final first = ref.watch(
        _libraryArtistsProvider.select(
          (s) => s.value?.map((artist) => artist.key).join('\n'),
        ),
      );
      return first == null ? null : ref.read(_libraryArtistsProvider).value;
    });

/// The Home shelf: saved results at once, then what the check finds, since
/// checking every artist can take minutes on a slow connection.
final homeNewReleasesProvider = StreamProvider.autoDispose<List<WeeklyRelease>>(
  (ref) async* {
    final artists = ref.watch(releaseArtistsProvider);
    if (artists == null || artists.isEmpty) {
      yield const [];
      return;
    }
    // Before extensions start, the feed is empty rather than checked.
    final ready = ref.watch(extensionProvider.select((s) => s.isInitialized));
    final checked = ready
        ? ref.watch(weeklyReleasesProvider(false).future)
        : null;
    List<WeeklyRelease> recent(WeeklyReleaseFeed feed) => feed
        .inPeriod(DateTime.now(), homeReleaseDays)
        .take(_homeReleaseLimit)
        .toList(growable: false);
    final prefs = await SharedPreferences.getInstance();
    yield recent(await WeeklyReleaseService.savedAsync(prefs, artists));
    if (checked != null) yield recent(await checked);
  },
);

final weeklyReleasesProvider = FutureProvider.autoDispose
    .family<WeeklyReleaseFeed, bool>((ref, refresh) async {
      final artists = ref.watch(releaseArtistsProvider);
      final extensions = ref.watch(
        extensionProvider.select(
          (s) => (
            isInitialized: s.isInitialized,
            extensions: s.extensions,
            priority: s.metadataProviderPriority,
          ),
        ),
      );
      if (artists == null || !extensions.isInitialized) {
        return const WeeklyReleaseFeed([]);
      }
      final state = ref.read(extensionProvider);
      final providers = {
        for (final provider in state.metadataProviders()) provider.id: provider,
      };
      final candidates = metadataLookupOrder(
        extensionState: state,
        allMetadataProviders: providers.keys.toList(),
        searchProvider: ref.watch(
          settingsProvider.select((s) => s.searchProvider),
        ),
      ).where(providers.containsKey);
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      final service = WeeklyReleaseService(
        preferences: SharedPreferences.getInstance(),
        loadArtist: (artist) async {
          if (cancelled) throw StateError('Weekly releases request cancelled');
          final directProvider = artist.providerId;
          if (directProvider != null && providers.containsKey(directProvider)) {
            try {
              final metadata = await PlatformBridge.getProviderMetadata(
                directProvider,
                'artist',
                stripPrefixedResourceId(artist.artistId),
              );
              if (metadata.isNotEmpty) {
                return (providerId: directProvider, metadata: metadata);
              }
            } catch (_) {
              // Only the original catalog can interpret this artist ID.
            }
          }
          // Older favorites may not have a provider ID. Resolve them by an
          // exact artist name in a search-capable metadata extension.
          for (final providerId in candidates) {
            if (providerId == directProvider) continue;
            if (cancelled) {
              throw StateError('Weekly releases request cancelled');
            }
            try {
              final matches = await PlatformBridge.customSearchWithExtension(
                providerId,
                artist.name,
                options: {
                  'filter':
                      providers[providerId]?.searchBehavior?.filterIdForKind(
                        'artist',
                      ) ??
                      'artist',
                  'limit': 10,
                },
              );
              if (cancelled) {
                throw StateError('Weekly releases request cancelled');
              }
              for (final match in matches) {
                if (match['name']?.toString().trim().toLowerCase() !=
                    artist.name.trim().toLowerCase()) {
                  continue;
                }
                final id = match['id']?.toString() ?? '';
                if (id.isEmpty) continue;
                final metadata = await PlatformBridge.getProviderMetadata(
                  providerId,
                  'artist',
                  stripPrefixedResourceId(id),
                );
                if (metadata.isNotEmpty) {
                  return (providerId: providerId, metadata: metadata);
                }
              }
            } catch (_) {
              // Try the next installed metadata provider.
            }
          }
          throw StateError('No installed provider can resolve this artist');
        },
      );
      return service.load(
        artists,
        refresh: refresh,
        isCancelled: () => cancelled,
      );
    });
