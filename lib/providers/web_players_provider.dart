import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/supported_locales.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/player_page/web_player.dart';
import 'package:mornye/services/player_page/web_player_speakers.dart';
import 'package:mornye/services/wanted_song.dart';
import 'package:mornye/utils/stream_source.dart';

/// The song as the extensions get one.
Map<String, Object?> _describe(WantedSong song) {
  final own = parseStreamSource(song.source);
  return {
    'name': song.title,
    'artists': song.artist,
    if (song.isrc.isNotEmpty) 'isrc': song.isrc,
    if (song.seconds > 0) 'duration_ms': song.seconds * 1000,
    if (own != null) ...{'id': own.trackId, 'provider_id': own.extensionId},
  };
}

/// The web players of the extensions that are on.
final webPlayerListProvider = Provider<List<WebPlayer>>((ref) {
  final ask = ref.watch(askExtensionProvider);
  final l10n = appLocalizationsFor(
    ref.watch(settingsProvider.select((settings) => settings.locale)),
  );
  WebPlayer player(Extension extension) => WebPlayer(
    id: extension.id,
    service: extension.displayName,
    name: l10n.audioOutputThisPhone,
    about: l10n.webPlayerOwn(extension.displayName),
    asks: l10n.webPlayerSignIn(extension.displayName),
    site: () async => WebPlayerSite.of(
      await ask(extension.id, 'player', const []),
      account: extension.id,
      hosts: extension.networkHosts,
    ),
    find: (song) async =>
        switch (await ask(extension.id, 'playerSong', [_describe(song)])) {
          {'id': final String id} when id.isNotEmpty => id,
          _ => null,
        },
  );
  return ref.watch(extensionsWithWebPlayersProvider).map(player).toList();
});

/// Offers the web players the extensions bring among the receivers.
final webPlayersProvider = Provider<WebPlayerSpeakers>((ref) {
  final speakers = WebPlayerSpeakers.instance;
  ref
    ..listen(
      webPlayerListProvider,
      (_, players) => speakers.use(players),
      fireImmediately: true,
    )
    ..onDispose(() => speakers.use(const []));
  return speakers;
});
