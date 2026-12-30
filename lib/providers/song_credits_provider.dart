import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/song_credits.dart';

/// Replaced in tests.
final songCreditsFinderProvider = Provider<SongCreditsFinder>(
  (ref) => SongCreditsFinder.instance,
);

/// Asks a linked service who made a song. Null while none is linked that
/// says so. A failure there gives nothing.
final linkedCreditsProvider =
    Provider<
      Future<Map<CreditGroup, List<CreditedPerson>>> Function(CreditedSong)?
    >((ref) {
      final linked = ref.watch(
        serviceLibraryProvider(
          LibraryService.spotify,
        ).select((state) => state.connected && state.playsSongs),
      );
      if (!linked) return null;
      final lookup = ref.watch(spotifySongLookupProvider);
      return (song) async {
        try {
          return await lookup.about((
                title: song.title,
                artist: song.artist,
                isrc: song.isrc,
                seconds: song.seconds,
                source: '',
              ), (client, uri) => client.creditsOf(uri)) ??
              const {};
        } on Object {
          return const {};
        }
      };
    });

/// The people who made a song.
final songCreditsProvider = FutureProvider.autoDispose
    .family<SongCredits, CreditedSong>((ref, song) async {
      final finder = ref.watch(songCreditsFinderProvider);
      final linked = ref.watch(linkedCreditsProvider);
      if (linked == null) return finder.find(song);
      final more = linked(song);
      final SongCredits found;
      try {
        found = await finder.find(song);
      } on Object {
        // One of the two is enough.
        final alone = const SongCredits().withMore(
          LibraryService.spotify.label,
          await more,
        );
        if (alone.isEmpty) rethrow;
        return alone;
      }
      return found.withMore(LibraryService.spotify.label, await more);
    }, retry: (_, _) => null);
