import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/services/song_credits.dart';

/// Replaced in tests.
final songCreditsFinderProvider = Provider<SongCreditsFinder>(
  (ref) => SongCreditsFinder.instance,
);

/// The people who made a song.
final songCreditsProvider = FutureProvider.autoDispose
    .family<SongCredits, CreditedSong>(
      (ref, song) => ref.watch(songCreditsFinderProvider).find(song),
      retry: (_, _) => null,
    );
