import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/providers/song_source_provider.dart';
import 'package:mornye/services/network_stream_quality.dart';
import 'package:mornye/services/streaming/song_copies.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';

/// Finds where catalog songs stream from, with the app's extensions, linked
/// accounts and download settings as they are when a song is asked for.
final songStreamsProvider = Provider<SongStreamResolver>((ref) {
  final container = ref.container;
  ref.onDispose(
    SongStreamResolver.instance.connect(() async {
      // A restored queue can play before the extensions are loaded.
      await container.read(extensionProvider.notifier).ensureInitialized();
      return (
        settings: container.read(settingsProvider),
        extensions: container.read(extensionProvider),
      );
    }),
  );
  ref.listen(
    settingsProvider.select((settings) => settings.streamedSongsKept),
    (_, gigabytes) =>
        unawaited(SongCopies.instance.resize(gigabytes * 1024 * 1024 * 1024)),
    fireImmediately: true,
  );
  ref.listen(
    settingsProvider.select((settings) => settings.streamedSongsAhead),
    (_, songs) => SongCopies.instance.ahead = songs,
    fireImmediately: true,
  );
  // Read for each song, as the connection changes while a list plays.
  SongStreamResolver.instance.choose = (media) async {
    final settings = container.read(settingsProvider);
    return (
      quality: streamQualityId(
        await onMobileData()
            ? settings.streamQualityMobile
            : settings.streamQualityWifi,
      ),
      provider: await container
          .read(songSourcesProvider.notifier)
          .chosenFor(media.source),
    );
  };
  SongStreamResolver.instance.accounts = () => askableSongAccounts(container);
  return SongStreamResolver.instance;
});

/// What extensions are asked for with one of [streamQualities]: their best
/// one without a name, else a general name the backend looks up.
String streamQualityId(String setting) => switch (setting) {
  AppSettings.streamQualityStandard => 'high',
  AppSettings.streamQualitySaver => 'low',
  _ => '',
};
