import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/home_layout.dart';
import 'package:mornye/models/home_listener.dart';
import 'package:mornye/providers/lastfm_home_provider.dart';
import 'package:mornye/services/lastfm/lastfm_service.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_api.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_service.dart';
import 'package:mornye/utils/home_sections.dart';

import 'support/lastfm_fakes.dart';
import 'support/scrobble_fakes.dart';

void main() {
  Future<(ProviderContainer, ListenBrainzService)> open({
    ListenBrainzAccount? listenBrainz,
    bool lastfm = false,
  }) async {
    final brainz = ListenBrainzService(
      api: FakeListenBrainzServer().api(),
      store: MemoryScrobbleStore<ListenBrainzAccount>(session: listenBrainz),
    );
    final store = MemoryLastfmStore();
    if (!lastfm) store.session = null;
    final last = LastfmService(api: FakeLastfmApi(), store: store);
    final container = ProviderContainer(
      overrides: [
        listenBrainzServiceProvider.overrideWithValue(brainz),
        lastfmServiceProvider.overrideWithValue(last),
      ],
    );
    addTearDown(() {
      container.dispose();
      brainz.dispose();
      last.dispose();
    });
    container.listen(homeListenerProvider, (_, _) {});
    await brainz.initialize();
    await last.initialize();
    return (container, brainz);
  }

  test('nobody is asked for until an account is connected', () async {
    final (container, _) = await open();
    expect(container.read(homeListenerProvider), isNull);
  });

  test('ListenBrainz leads, and Last.fm fills in without it', () async {
    final (container, brainz) = await open(
      listenBrainz: listenBrainzTestAccount,
      lastfm: true,
    );
    expect(container.read(homeListenerProvider), (
      source: ListeningSource.listenBrainz,
      user: 'listener',
      access: listenBrainzDefaultServer,
    ));
    await brainz.disconnect();
    expect(
      container.read(homeListenerProvider)?.source,
      ListeningSource.lastfm,
    );
  });

  test('a section names the service that fills it', () async {
    final l10n = await AppLocalizations.delegate.load(
      AppLocalizations.supportedLocales.first,
    );
    String name(ListeningSource? of) =>
        homeSourceName(l10n, HomeSection.lastfmAlbums, listening: of);
    expect(name(ListeningSource.listenBrainz), 'ListenBrainz');
    expect(name(ListeningSource.lastfm), 'Last.fm');
    expect(name(null), contains('ListenBrainz'));
    expect(homeSourceName(l10n, HomeSection.quickPlay), 'Mornye');
  });
}
