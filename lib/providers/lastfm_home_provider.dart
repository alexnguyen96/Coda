import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/home_listener.dart';
import 'package:mornye/models/lastfm_pick.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/lastfm/lastfm_reader.dart';
import 'package:mornye/services/lastfm/lastfm_service.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_reader.dart';
import 'package:mornye/services/listenbrainz/listenbrainz_service.dart';
import 'package:mornye/services/music_catalog.dart';
import 'package:mornye/services/scrobbling/listening_reader.dart';
import 'package:mornye/services/scrobbling/listening_shelves.dart';
import 'package:mornye/services/scrobbling/scrobbler.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('LastfmHome');

final lastfmServiceProvider = Provider<LastfmService>(
  (ref) => ref.watch(musicPlayerRuntimeProvider).lastfm,
);

final listenBrainzServiceProvider = Provider<ListenBrainzService>(
  (ref) => ref.watch(musicPlayerRuntimeProvider).listenBrainz,
);

final musicCatalogProvider = Provider<MusicCatalog>((ref) {
  final catalog = MusicCatalog();
  ref.onDispose(catalog.close);
  return catalog;
});

/// Who Home's listening shelves are for: null until an account is connected.
/// ListenBrainz leads where both are, as it is open to everyone.
final homeListenerProvider =
    NotifierProvider<HomeListenerNotifier, HomeListener?>(
      HomeListenerNotifier.new,
    );

class HomeListenerNotifier extends Notifier<HomeListener?> {
  @override
  HomeListener? build() {
    final listenBrainz = ref.watch(listenBrainzServiceProvider);
    final lastfm = ref.watch(lastfmServiceProvider);
    void changed() => state = _of(listenBrainz, lastfm);
    for (final service in <Scrobbler>[listenBrainz, lastfm]) {
      service.addListener(changed);
      ref.onDispose(() => service.removeListener(changed));
      unawaited(service.initialize());
    }
    return _of(listenBrainz, lastfm);
  }

  static HomeListener? _of(
    ListenBrainzService listenBrainz,
    LastfmService lastfm,
  ) {
    // Last.fm waits for word of ListenBrainz, so that Home does not start
    // with the one and go on with the other.
    if (!listenBrainz.initialized && listenBrainz.problem == null) return null;
    if ((listenBrainz.username, listenBrainz.server) case (
      final user?,
      final server?,
    )) {
      return (source: ListeningSource.listenBrainz, user: user, access: server);
    }
    final user = lastfm.username;
    if (user == null || !lastfm.configured) return null;
    return (source: ListeningSource.lastfm, user: user, access: lastfm.apiKey);
  }
}

final listeningReaderProvider = Provider.family<ListeningReader, HomeListener>((
  ref,
  listener,
) {
  final reader = switch (listener.source) {
    ListeningSource.listenBrainz => ListenBrainzReader(server: listener.access),
    ListeningSource.lastfm => LastfmReader(apiKey: listener.access),
  };
  ref.onDispose(reader.close);
  return reader;
});

/// When the person last asked for fresh shelves, or null.
final lastfmRefreshProvider = NotifierProvider<LastfmRefresh, DateTime?>(
  LastfmRefresh.new,
);

class LastfmRefresh extends Notifier<DateTime?> {
  @override
  DateTime? build() => null;

  /// Looks every shelf up again.
  void now() {
    _forgetAnswers();
    state = DateTime.now();
  }

  /// Looks up again what has grown old, as when the app comes back.
  void whatIsOld() {
    _forgetAnswers();
    ref.invalidate(lastfmShelfProvider);
  }

  /// Answers kept for the shelves of one round go with their reader.
  void _forgetAnswers() => ref.invalidate(listeningReaderProvider);
}

typedef SavedShelf = ({DateTime at, List<LastfmPick> picks});

/// What a shelf showed last, so Home opens with it and without a network.
@visibleForTesting
class LastfmShelfStore {
  const LastfmShelfStore();

  static String _key(HomeListener of, LastfmShelf shelf) =>
      '${of.source.name.toLowerCase()}_home_v1:'
      '${of.user.toLowerCase()}:${shelf.name}';

  Future<SavedShelf?> read(HomeListener of, LastfmShelf shelf) async {
    final raw = (await SharedPreferences.getInstance()).getString(
      _key(of, shelf),
    );
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map || json['picks'] is! List) return null;
      final at = DateTime.tryParse('${json['at']}');
      if (at == null) return null;
      return (
        at: at,
        picks: [
          for (final pick in json['picks'] as List) ?LastfmPick.fromJson(pick),
        ],
      );
    } on FormatException {
      return null;
    }
  }

  Future<void> write(
    HomeListener of,
    LastfmShelf shelf,
    List<LastfmPick> picks,
    DateTime at,
  ) async {
    await (await SharedPreferences.getInstance()).setString(
      _key(of, shelf),
      jsonEncode({'at': at.toIso8601String(), 'picks': picks}),
    );
  }
}

/// What one listening shelf of Home shows: at once what it showed last, then
/// what is found when that has grown old.
final lastfmShelfProvider =
    StreamProvider.family<List<LastfmPick>, LastfmShelf>((ref, shelf) async* {
      final listener = ref.watch(homeListenerProvider);
      if (listener == null) {
        yield const [];
        return;
      }
      final asked = ref.watch(lastfmRefreshProvider);
      const store = LastfmShelfStore();
      final saved = await store.read(listener, shelf);
      if (saved != null) yield saved.picks;
      final now = DateTime.now();
      if (saved != null) {
        final age = now.difference(saved.at);
        final fresh = !age.isNegative && age < shelf.lifetime;
        if (fresh && (asked == null || saved.at.isAfter(asked))) return;
      }
      try {
        final picks = await ListeningShelves(
          reader: ref.read(listeningReaderProvider(listener)),
          catalog: ref.read(musicCatalogProvider),
          user: listener.user,
        ).load(shelf);
        // An empty answer after a full one is a bad day there.
        if (picks.isEmpty && (saved?.picks.isNotEmpty ?? false)) return;
        await store.write(listener, shelf, picks, now);
        yield picks;
      } on Object catch (error) {
        _log.w('Could not fill ${shelf.name}: ${error.runtimeType}');
        if (saved == null) yield const [];
      }
    });
