import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/lastfm_pick.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/lastfm/lastfm_reader.dart';
import 'package:mornye/services/lastfm/lastfm_service.dart';
import 'package:mornye/services/lastfm/lastfm_shelves.dart';
import 'package:mornye/services/music_catalog.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('LastfmHome');

final lastfmServiceProvider = Provider<LastfmService>(
  (ref) => ref.watch(musicPlayerRuntimeProvider).lastfm,
);

final musicCatalogProvider = Provider<MusicCatalog>((ref) {
  final catalog = MusicCatalog();
  ref.onDispose(catalog.close);
  return catalog;
});

typedef LastfmListener = ({String user, String apiKey});

/// Who Home's Last.fm shelves are for: null until an account is connected.
final lastfmListenerProvider =
    NotifierProvider<LastfmListenerNotifier, LastfmListener?>(
      LastfmListenerNotifier.new,
    );

class LastfmListenerNotifier extends Notifier<LastfmListener?> {
  @override
  LastfmListener? build() {
    final service = ref.watch(lastfmServiceProvider);
    void changed() => state = _of(service);
    service.addListener(changed);
    ref.onDispose(() => service.removeListener(changed));
    unawaited(service.initialize());
    return _of(service);
  }

  static LastfmListener? _of(LastfmService service) {
    final user = service.username;
    if (user == null || !service.configured) return null;
    return (user: user, apiKey: service.apiKey);
  }
}

final lastfmReaderProvider = Provider.family<LastfmReader, String>((
  ref,
  apiKey,
) {
  final reader = LastfmReader(apiKey: apiKey);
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
  void _forgetAnswers() => ref.invalidate(lastfmReaderProvider);
}

typedef SavedShelf = ({DateTime at, List<LastfmPick> picks});

/// What a shelf showed last, so Home opens with it and without a network.
@visibleForTesting
class LastfmShelfStore {
  const LastfmShelfStore();

  static String _key(String user, LastfmShelf shelf) =>
      'lastfm_home_v1:${user.toLowerCase()}:${shelf.name}';

  Future<SavedShelf?> read(String user, LastfmShelf shelf) async {
    final raw = (await SharedPreferences.getInstance()).getString(
      _key(user, shelf),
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
    String user,
    LastfmShelf shelf,
    List<LastfmPick> picks,
    DateTime at,
  ) async {
    await (await SharedPreferences.getInstance()).setString(
      _key(user, shelf),
      jsonEncode({'at': at.toIso8601String(), 'picks': picks}),
    );
  }
}

/// What one Last.fm shelf of Home shows: at once what it showed last, then
/// what is found when that has grown old.
final lastfmShelfProvider =
    StreamProvider.family<List<LastfmPick>, LastfmShelf>((ref, shelf) async* {
      final listener = ref.watch(lastfmListenerProvider);
      if (listener == null) {
        yield const [];
        return;
      }
      final asked = ref.watch(lastfmRefreshProvider);
      const store = LastfmShelfStore();
      final saved = await store.read(listener.user, shelf);
      if (saved != null) yield saved.picks;
      final now = DateTime.now();
      if (saved != null) {
        final age = now.difference(saved.at);
        final fresh = !age.isNegative && age < shelf.lifetime;
        if (fresh && (asked == null || saved.at.isAfter(asked))) return;
      }
      try {
        final picks = await LastfmShelves(
          reader: ref.read(lastfmReaderProvider(listener.apiKey)),
          catalog: ref.read(musicCatalogProvider),
          user: listener.user,
        ).load(shelf);
        // An empty answer after a full one is a bad day at Last.fm.
        if (picks.isEmpty && (saved?.picks.isNotEmpty ?? false)) return;
        await store.write(listener.user, shelf, picks, now);
        yield picks;
      } on Object catch (error) {
        _log.w('Could not fill ${shelf.name}: ${error.runtimeType}');
        if (saved == null) yield const [];
      }
    });
