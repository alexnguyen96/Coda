import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/supported_locales.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_lyrics_account.dart';
import 'package:mornye/services/service_library/spotify_song_lookup.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/services/spotify_connect/connect_here.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';
import 'package:mornye/services/streaming/song_account.dart';
import 'package:mornye/utils/request_pace.dart';

/// Talks to Spotify as its own apps do, with the linked account. Throws
/// [ServiceException] when none is linked that may.
Future<T> talkToSpotify<T>(
  ProviderContainer container,
  Future<T> Function(SpotifyLibraryClient client) use,
) => container
    .read(serviceLibraryProvider(LibraryService.spotify).notifier)
    .talk(
      (client) => client is SpotifyLibraryClient
          ? use(client)
          : throw const ServiceException(ServiceProblem.signedOut),
      web: _songHttp(),
    );

/// The sign-in behind the lyrics Spotify's own apps show, which the native
/// lyrics search asks for.
final spotifyLyricsProvider = Provider<SpotifyLyricsAccount>((ref) {
  final container = ref.container;
  return SpotifyLyricsAccount(
    wanted: () => container
        .read(settingsProvider)
        .lyricsProviders
        .contains(SpotifyLyricsAccount.sourceId),
    talk: <T>(use) => talkToSpotify(container, use),
  );
});

/// Finds songs at Spotify for what it tells about them.
final spotifySongLookupProvider = Provider<SpotifySongLookup>((ref) {
  final container = ref.container;
  return SpotifySongLookup(<T>(use) => talkToSpotify(container, use));
});

/// Offers the speakers of the linked Spotify account among the receivers for
/// as long as it is linked.
final spotifyConnectProvider = Provider<SpotifyConnect>((ref) {
  final container = ref.container;
  final connect = SpotifyConnect.instance;
  ConnectHere here() {
    final l10n = appLocalizationsFor(ref.read(settingsProvider).locale);
    return ConnectHere(
      name: l10n.audioOutputThisPhone,
      about: l10n.audioOutputConnectHere,
      asks: l10n.audioOutputConnectSignIn,
    );
  }

  ref
    ..listen(
      serviceLibraryProvider(LibraryService.spotify).select(
        (state) => (
          linked: state.connected && state.playsSongs && !state.connecting,
          user: state.user,
        ),
      ),
      (before, now) {
        connect.use(
          now.linked
              ? ConnectAccount(
                  talk: <T>(use) => talkToSpotify(container, use),
                  find: ref.read(spotifySongLookupProvider).addressOf,
                  here: here(),
                )
              : null,
        );
        // The player of this phone does not stay signed in to an account
        // that is no longer the one here.
        if (before?.user != null && before?.user != now.user) {
          unawaited(here().forget());
        }
      },
      fireImmediately: true,
    )
    ..onDispose(() => connect.use(null));
  return connect;
});

/// Plays songs with the linked Spotify account.
final spotifySongsProvider = Provider<SpotifySongs>((ref) {
  final container = ref.container;
  final account = serviceLibraryProvider(LibraryService.spotify);
  final songs = SpotifySongs(
    samples: Platform.isIOS || Platform.isMacOS,
    talk: <T>(use) => talkToSpotify(container, use),
  );
  // Another sign-in starts afresh, also one of the same person.
  ref.listen(account.select((state) => (state.user, state.connecting)), (
    before,
    now,
  ) {
    if (before != null && !now.$2) unawaited(songs.signOut());
  });
  return songs;
});

/// A song waits for no service as long as a library can.
ServiceHttp _songHttp() => ServiceHttp(
  pace: RequestPace(Duration.zero),
  wait: (time) => time > const Duration(seconds: 3)
      ? throw const ServiceException(ServiceProblem.busy)
      : Future<void>.delayed(time),
);

/// The accounts songs can play with, those the person turned on.
final songAccountsProvider = Provider<List<SongAccount>>((ref) {
  final on = ref.watch(
    settingsProvider.select((settings) => settings.streamingServices),
  );
  if (!on.contains(LibraryService.spotify.name)) return const [];
  final connected = ref.watch(
    serviceLibraryProvider(
      LibraryService.spotify,
    ).select((state) => state.playsSongs),
  );
  return connected ? [ref.watch(spotifySongsProvider)] : const [];
});

/// The [songAccountsProvider] a song is worth asking for now, once the
/// stored sign-ins are read. One that plays nothing to this person is left
/// alone until they change something.
Future<List<SongAccount>> askableSongAccounts(
  ProviderContainer container,
) async {
  if (container.read(settingsProvider).streamingServices.isEmpty) {
    return const [];
  }
  await container
      .read(serviceLibraryProvider(LibraryService.spotify).notifier)
      .whenRead();
  return [
    for (final account in container.read(songAccountsProvider))
      if (account is! SpotifySongs || account.problem.value == null) account,
  ];
}
