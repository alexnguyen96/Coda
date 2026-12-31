import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/library_copy.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/network_stream_quality.dart';
import 'package:mornye/services/service_library/library_copier.dart';
import 'package:mornye/services/service_library/library_copy_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/utils/request_pace.dart';

final _log = AppLogger('LibraryCopy');

/// Makes the connection of a copy, which leaves the services more time
/// between two requests than reading does, as it makes many more.
final libraryCopyHttpProvider = Provider<ServiceHttp Function()>(
  (_) =>
      () => ServiceHttp(pace: RequestPace(const Duration(milliseconds: 300))),
);

final libraryCopyOnMobileProvider = Provider<Future<bool> Function()>(
  (_) => onMobileData,
);

final libraryCopyClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

/// The ways between services that both have an account linked.
final openCopyRoutesProvider = Provider<List<LibraryCopyRoute>>((ref) {
  final linked = {
    for (final service in LibraryService.values)
      if (ref.watch(
        serviceLibraryProvider(service).select((state) => state.connected),
      ))
        service,
  };
  return [
    for (final route in libraryCopyRoutes)
      if (linked.contains(route.from) && linked.contains(route.to)) route,
  ];
});

/// How the copy of a route stands, as [LibraryCopyRecord] has it.
@immutable
class LibraryCopyResult {
  const LibraryCopyResult({
    this.copied = 0,
    this.finishedAt,
    this.open = false,
    this.missing = const [],
  });

  LibraryCopyResult.of(LibraryCopyRecord record)
    : copied = record.copied,
      finishedAt = record.finishedAt,
      open = record.open,
      missing = [...record.missing.values];

  final int copied;
  final DateTime? finishedAt;
  final bool open;
  final List<LibraryCopyMissing> missing;
}

@immutable
class LibraryCopyState {
  const LibraryCopyState({
    this.loaded = false,
    this.choices = const {},
    this.wifiOnly = false,
    this.results = const {},
    this.running,
    this.progress,
    this.failed,
    this.failure,
  });

  final bool loaded;
  final Map<LibraryCopyRoute, LibraryCopyChoice> choices;

  /// Whether copies that begin by themselves wait for Wi-Fi.
  final bool wifiOnly;
  final Map<LibraryCopyRoute, LibraryCopyResult> results;

  /// The copy under way. Without a [progress] it still reads the libraries.
  final LibraryCopyRoute? running;
  final LibraryCopyProgress? progress;

  /// The copy that failed last, and why.
  final LibraryCopyRoute? failed;
  final LibraryCopyFailure? failure;

  LibraryCopyChoice choice(LibraryCopyRoute route) =>
      choices[route] ?? const LibraryCopyChoice();

  LibraryCopyResult result(LibraryCopyRoute route) =>
      results[route] ?? const LibraryCopyResult();

  LibraryCopyState copyWith({
    bool? loaded,
    Map<LibraryCopyRoute, LibraryCopyChoice>? choices,
    bool? wifiOnly,
    Map<LibraryCopyRoute, LibraryCopyResult>? results,
    LibraryCopyRoute? Function()? running,
    LibraryCopyProgress? Function()? progress,
    ({LibraryCopyRoute route, LibraryCopyFailure why})? Function()? failure,
  }) => LibraryCopyState(
    loaded: loaded ?? this.loaded,
    choices: choices ?? this.choices,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    results: results ?? this.results,
    running: running == null ? this.running : running(),
    progress: progress == null ? this.progress : progress(),
    failed: failure == null ? failed : failure()?.route,
    failure: failure == null ? this.failure : failure()?.why,
  );
}

/// Copies what a person keeps at one music service to another, once or as
/// new things come. The shell calls [LibraryCopyNotifier.check].
final libraryCopyProvider =
    NotifierProvider<LibraryCopyNotifier, LibraryCopyState>(
      LibraryCopyNotifier.new,
    );

class LibraryCopyNotifier extends Notifier<LibraryCopyState> {
  static const _daily = Duration(hours: 24);

  /// How long a service that failed is left alone.
  static const _rest = Duration(hours: 2);

  /// How often to look whether something is due while the app stays open.
  static const _looks = Duration(hours: 1);

  /// How old the lists of the libraries may be when a copy begins.
  static const _fresh = Duration(minutes: 10);

  late Future<void> _loading;
  final _records = <LibraryCopyRoute, LibraryCopyRecord>{};
  Future<void>? _run;
  Timer? _next;

  /// Moves on when the copy under way is to stop.
  int _turn = 0;

  LibraryCopyStore get _store =>
      LibraryCopyStore(ref.read(serviceAccountStoreProvider).directory);
  DateTime _now() => ref.read(libraryCopyClockProvider)();

  @override
  LibraryCopyState build() {
    _loading = _load();
    for (final service in LibraryService.values) {
      ref.listen(
        serviceLibraryProvider(service).select((state) => state.connected),
        (before, now) {
          // The next one to sign in may be somebody else.
          if (before == true && !now) unawaited(_forget(service));
        },
      );
    }
    ref.onDispose(() {
      _turn++;
      _next?.cancel();
    });
    return const LibraryCopyState();
  }

  Future<void> _load() async {
    final choices = await _store.readChoices();
    for (final route in libraryCopyRoutes) {
      _records[route] = await _store.readRecord(route);
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      loaded: true,
      choices: choices.routes,
      wifiOnly: choices.wifiOnly,
      results: _results(),
    );
  }

  Map<LibraryCopyRoute, LibraryCopyResult> _results() => {
    for (final MapEntry(:key, :value) in _records.entries)
      key: LibraryCopyResult.of(value),
  };

  Future<void> _saveChoices() async {
    try {
      await _store.writeChoices((
        routes: state.choices,
        wifiOnly: state.wifiOnly,
      ));
    } on Object catch (error) {
      _log.w('Could not keep what to copy: ${error.runtimeType}');
    }
  }

  Future<void> _saveRecord(LibraryCopyRoute route) async {
    final record = _records[route];
    if (record == null) return;
    try {
      await _store.writeRecord(route, record);
    } on Object catch (error) {
      _log.w('Could not keep what was copied: ${error.runtimeType}');
    }
  }

  Future<void> choose(LibraryCopyRoute route, LibraryCopyChoice choice) async {
    await _loading;
    if (!ref.mounted) return;
    final before = state.choice(route);
    state = state.copyWith(choices: {...state.choices, route: choice});
    // One that is chosen again is wanted again, also where its copy was
    // deleted.
    final old = before.playlists;
    if (old != null) {
      final record = _records[route];
      final chosen =
          choice.playlists ??
          {
            for (final playlist in LibraryCopier.playlistsOf(
              ref.read(serviceLibraryProvider(route.from)).library,
            ))
              playlist.id,
          };
      for (final id in chosen.difference(old)) {
        record?.forgetPlaylist(id);
      }
      await _saveRecord(route);
    }
    await _saveChoices();
  }

  Future<void> setWifiOnly(bool value) async {
    await _loading;
    if (!ref.mounted) return;
    state = state.copyWith(wifiOnly: value);
    await _saveChoices();
  }

  /// Goes on with a copy that broke off, and copies what is new where that is
  /// due.
  Future<void> check() async {
    await _loading;
    if (!ref.mounted) return;
    _next?.cancel();
    _next = Timer(_looks, () => unawaited(check()));
    for (final service in LibraryService.values) {
      await ref.read(serviceLibraryProvider(service).notifier).whenRead();
      if (!ref.mounted) return;
    }
    for (final route in libraryCopyRoutes) {
      if (_run != null || !_isDue(route)) continue;
      if (state.wifiOnly && await ref.read(libraryCopyOnMobileProvider)()) {
        return;
      }
      if (!ref.mounted) return;
      await copy(route);
      if (!ref.mounted) return;
    }
  }

  bool _isDue(LibraryCopyRoute route) {
    final record = _records[route];
    if (record == null || state.choice(route).isEmpty) return false;
    if (!_connected(route)) return false;
    final now = _now();
    if (record.open) {
      final failed = record.failedAt;
      return failed == null || now.difference(failed) >= _rest;
    }
    final last = record.startedAt;
    return state.choice(route).daily &&
        (last == null || now.difference(last) >= _daily);
  }

  bool _connected(LibraryCopyRoute route) =>
      ref.read(serviceLibraryProvider(route.from)).connected &&
      ref.read(serviceLibraryProvider(route.to)).connected;

  /// Copies everything chosen for [route] that is not there yet.
  Future<void> copy(LibraryCopyRoute route) =>
      _run ??= _copy(route).whenComplete(() => _run = null);

  /// Ends the copy under way after the step it is at. It begins again only
  /// when the person says so, or with the next daily one.
  Future<void> stop() async {
    final route = state.running;
    if (route == null) return;
    _turn++;
    _records[route]?.open = false;
    await _run;
    await _saveRecord(route);
    if (ref.mounted) state = state.copyWith(results: _results());
  }

  /// Asks once more for what the other service did not have.
  Future<void> lookAgain(LibraryCopyRoute route) async {
    await _loading;
    if (_run != null) return;
    _records[route]?.lookAgain();
    await copy(route);
  }

  Future<ServiceLibrary> _library(LibraryService service) async {
    final account = ref.read(serviceLibraryProvider(service).notifier);
    await account.whenRead();
    final read = ref.read(serviceLibraryProvider(service));
    final at = read.library.syncedAt;
    if (read.syncing || at == null || _now().difference(at) > _fresh) {
      await account.sync();
    }
    final state = ref.read(serviceLibraryProvider(service));
    final problem = state.problem;
    if (!state.connected || problem != null && !problem.passing) {
      throw LibraryCopyFailure(
        service,
        ServiceException(problem ?? ServiceProblem.signedOut, state.status),
      );
    }
    // A list that could not be read whole would look like things missing.
    if (state.library.syncedAt == null) {
      throw LibraryCopyFailure(
        service,
        ServiceException(problem ?? ServiceProblem.unexpected, state.status),
      );
    }
    return state.library;
  }

  /// The playlists both services have already, as the Library pairs them.
  Map<String, String> _links(LibraryCopyRoute route) {
    String idAt(LibraryService service, String local) =>
        local.substring(service.localPlaylistId('').length);
    return {
      for (final twins in ref.read(playlistTwinsProvider))
        if ((twins[route.from], twins[route.to]) case (final from?, final to?))
          idAt(route.from, from): idAt(route.to, to),
    };
  }

  Future<void> _copy(LibraryCopyRoute route) async {
    await _loading;
    if (!ref.mounted) return;
    final turn = ++_turn;
    bool stopped() => turn != _turn || !ref.mounted;
    final record = _records[route]!;
    final back = (from: route.to, to: route.from);
    record
      ..open = true
      ..startedAt = _now()
      ..failedAt = null;
    state = state.copyWith(
      running: () => route,
      progress: () => null,
      failure: () => null,
    );
    await _saveRecord(route);
    final before = record.copied;
    LibraryCopyFailure? failure;
    try {
      final [source, target] = await Future.wait([
        _library(route.from),
        _library(route.to),
      ]);
      if (stopped()) return;
      final open = ref.read(libraryCopyHttpProvider);
      ServiceLibraryNotifier account(LibraryService service) =>
          ref.read(serviceLibraryProvider(service).notifier);
      await account(route.from).talk(
        web: open(),
        (from) => account(route.to).talk(
          web: open(),
          (to) => LibraryCopier(
            route: route,
            from: from,
            to: to,
            source: source,
            target: target,
            choice: state.choice(route),
            record: record,
            back: _records[back]!,
            links: _links(route),
            save: () async {
              await _saveRecord(route);
              await _saveRecord(back);
            },
            stopped: stopped,
            onProgress: (progress) {
              if (!stopped()) {
                state = state.copyWith(progress: () => progress);
              }
            },
            now: _now,
          ).run(),
        ),
      );
      record
        ..open = false
        ..finishedAt = _now();
    } on LibraryCopyStopped {
      // What was copied until then stays.
    } on LibraryCopyFailure catch (error) {
      failure = error;
    } on Object catch (error) {
      if (!stopped()) {
        _log.w('A copy failed: ${error.runtimeType}');
        failure = LibraryCopyFailure(
          route.to,
          error is ServiceException
              ? error
              : const ServiceException(ServiceProblem.unexpected),
        );
      }
    }
    if (failure != null && !stopped()) {
      _log.w('A copy broke off: $failure');
      switch (failure.cause.problem) {
        // It goes on as soon as the app is back.
        case ServiceProblem.offline:
        // These ask for the person.
        case ServiceProblem.signedOut ||
            ServiceProblem.refused ||
            ServiceProblem.nameless:
          record.open = false;
        case ServiceProblem.slow ||
            ServiceProblem.busy ||
            ServiceProblem.unexpected:
          record.failedAt = _now();
      }
    }
    if (_records[route] == record) await _saveRecord(route);
    if (!ref.mounted) return;
    final why = turn == _turn ? failure : null;
    state = state.copyWith(
      running: () => null,
      progress: () => null,
      results: _results(),
      failure: () => why == null ? null : (route: route, why: why),
    );
    if (record.copied > before) {
      // The Library shows what has come to the other service.
      unawaited(ref.read(serviceLibraryProvider(route.to).notifier).sync());
    }
  }

  /// Lets go of what was copied from and to [service].
  Future<void> _forget(LibraryService service) async {
    await _loading;
    if (!ref.mounted) return;
    _turn++;
    for (final route in libraryCopyRoutes) {
      if (route.from != service && route.to != service) continue;
      _records[route] = LibraryCopyRecord();
    }
    state = state.copyWith(
      choices: {
        for (final MapEntry(:key, :value) in state.choices.entries)
          key: key.from == service || key.to == service
              ? value.copyWith(daily: false, playlists: () => null)
              : value,
      },
      results: _results(),
      failure: () => null,
    );
    await _run;
    try {
      for (final route in libraryCopyRoutes) {
        if (route.from == service || route.to == service) {
          await _store.deleteRecord(route);
        }
      }
    } on Object catch (error) {
      _log.w('Could not forget what was copied: ${error.runtimeType}');
    }
    await _saveChoices();
  }
}
