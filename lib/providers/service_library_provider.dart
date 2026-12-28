import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_sync.dart';
import 'package:mornye/services/service_library/apple_music_client.dart';
import 'package:mornye/services/service_library/service_account_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_sign_in.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

final _log = AppLogger('ServiceLibrary');

final serviceAccountStoreProvider = Provider<ServiceAccountStore>(
  (_) => const ServiceAccountStore(),
);

/// Makes the connection for one sign-in or one sync.
final serviceHttpProvider = Provider<ServiceHttp Function()>(
  (_) => ServiceHttp.new,
);

/// Opens Spotify's sign-in page.
final serviceBrowserProvider = Provider<Future<bool> Function(Uri page)>(
  (_) =>
      (page) => launchUrl(
        page,
        // Over the app on an iPhone, where the way back closes it.
        mode: Platform.isIOS
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
      ),
);

/// What a person keeps at Spotify or Apple Music.
final serviceLibraryProvider =
    NotifierProvider.family<
      ServiceLibraryNotifier,
      ServiceLibraryState,
      LibraryService
    >(ServiceLibraryNotifier.new);

@immutable
class ServiceLibraryState {
  const ServiceLibraryState({
    this.loaded = false,
    this.user,
    this.library = ServiceLibrary.empty,
    this.waiting = false,
    this.connecting = false,
    this.syncing = false,
    this.done = 0,
    this.total = 0,
    this.problem,
  });

  /// Whether the stored sign-in has been read.
  final bool loaded;

  /// Who is signed in; null when nobody is.
  final String? user;
  final ServiceLibrary library;

  /// Whether the browser has the sign-in page.
  final bool waiting;
  final bool connecting;
  final bool syncing;

  /// How far a sync is, in playlists.
  final int done;
  final int total;

  /// Why the last sign-in or sync failed.
  final ServiceProblem? problem;

  bool get connected => user != null;

  ServiceLibraryState copyWith({
    bool? loaded,
    String? Function()? user,
    ServiceLibrary? library,
    bool? waiting,
    bool? connecting,
    bool? syncing,
    int? done,
    int? total,
    ServiceProblem? Function()? problem,
  }) => ServiceLibraryState(
    loaded: loaded ?? this.loaded,
    user: user == null ? this.user : user(),
    library: library ?? this.library,
    waiting: waiting ?? this.waiting,
    connecting: connecting ?? this.connecting,
    syncing: syncing ?? this.syncing,
    done: done ?? this.done,
    total: total ?? this.total,
    problem: problem == null ? this.problem : problem(),
  );
}

class ServiceLibraryNotifier extends Notifier<ServiceLibraryState> {
  ServiceLibraryNotifier(this.service);

  final LibraryService service;

  /// How old what was read may be when the Library opens.
  static const _fresh = Duration(hours: 12);
  static const _largestPicture = 12 * 1024 * 1024;

  late Future<void> _loading;
  Map<String, dynamic>? _session;
  SignInDoor? _door;

  /// Moves on with every sign-out, so that work begun before it is dropped.
  int _turn = 0;
  ServiceClient? _client;
  Future<void>? _sync;
  int _syncTurn = 0;

  ServiceAccountStore get _store => ref.read(serviceAccountStoreProvider);

  @override
  ServiceLibraryState build() {
    ref.onDispose(() {
      _turn++;
      _client?.close();
      unawaited(_door?.close());
    });
    _loading = _load();
    return const ServiceLibraryState();
  }

  Future<void> _load() async {
    ServiceAccount? account;
    var library = ServiceLibrary.empty;
    try {
      account = await _store.readAccount(service);
      if (account != null) library = await _store.readLibrary(service);
    } on Object catch (error) {
      _log.w('Could not read the ${service.name} account: $error');
    }
    if (!ref.mounted) return;
    _session = account?.session;
    state = state.copyWith(
      loaded: true,
      user: () => account?.user,
      library: library,
    );
  }

  ServiceClient _open(Map<String, dynamic> session, {ServiceHttp? web}) {
    final turn = _turn;
    Future<void> keep(Map<String, dynamic> next) async {
      if (turn != _turn || !ref.mounted) return;
      _session = next;
      final user = state.user;
      if (user != null) {
        await _store.writeAccount(service, (user: user, session: next));
      }
    }

    final connection = web ?? ref.read(serviceHttpProvider)();
    final client = switch (service) {
      LibraryService.spotify => switch (SpotifySession.fromJson(session)) {
        final session? => SpotifyClient(
          session: session,
          onSession: (next) => keep(next.toJson()),
          web: connection,
        ),
        null => null,
      },
      LibraryService.appleMusic => switch (AppleMusicSession.fromJson(
        session,
      )) {
        final session? => AppleMusicClient(
          session: session,
          onSession: (next) => keep(next.toJson()),
          web: connection,
        ),
        null => null,
      },
    };
    if (client != null) return client;
    connection.close();
    throw const ServiceException(ServiceProblem.signedOut);
  }

  /// Signs in with [session] once the service has accepted it.
  Future<bool> _connect(
    Future<Map<String, dynamic>> Function(ServiceHttp web) session,
  ) async {
    await _loading;
    if (!ref.mounted || state.connecting) return false;
    final turn = _turn;
    state = state.copyWith(connecting: true, problem: () => null);
    final web = ref.read(serviceHttpProvider)();
    final before = _session;
    ServiceProblem? problem;
    String? user;
    try {
      // The client leaves a renewed session in its place.
      _session = await session(web);
      user = await _open(_session!, web: web).account();
      if (turn != _turn || !ref.mounted) return false;
      await _store.writeAccount(service, (user: user, session: _session!));
    } on ServiceException catch (error) {
      problem = error.problem;
    } on Object catch (error) {
      problem = ServiceProblem.unexpected;
      _log.w('Could not sign in at ${service.name}: ${error.runtimeType}');
    } finally {
      web.close();
    }
    if (turn != _turn || !ref.mounted) return false;
    if (problem != null) _session = before;
    state = state.copyWith(
      connecting: false,
      waiting: false,
      user: problem == null ? () => user : null,
      problem: () => problem,
    );
    if (problem != null) return false;
    unawaited(sync());
    return true;
  }

  /// Signs in at Apple Music with what the person [pasted].
  Future<bool> useMediaUserToken(String pasted) {
    assert(service == LibraryService.appleMusic);
    final token = readMediaUserToken(pasted);
    if (token == null) {
      state = state.copyWith(problem: () => ServiceProblem.signedOut);
      return Future.value(false);
    }
    return _connect((_) async => AppleMusicSession(user: token).toJson());
  }

  /// The album called [id] as the service listed it.
  Future<ServiceAlbum?> album(String id) async {
    await _loading;
    if (!ref.mounted) return null;
    return state.library.albums.where((album) => album.id == id).firstOrNull;
  }

  Future<String?> spotifyApp() => _store.readSpotifyApp();

  /// The address the person's app at Spotify has to allow.
  static String get spotifyRedirect => isDesktopPlatform
      ? SpotifySignIn.computerRedirect
      : SpotifySignIn.phoneRedirect;

  /// Opens Spotify's page for the person's app [clientId]. The answer comes
  /// to [finishSpotify]. [farewell] is what a browser on a computer says
  /// once it has brought it.
  Future<void> beginSpotify(String clientId, {required String farewell}) async {
    assert(service == LibraryService.spotify);
    await cancelSignIn();
    final signIn = SpotifySignIn.start(
      clientId: clientId,
      redirect: spotifyRedirect,
    );
    final turn = _turn;
    state = state.copyWith(waiting: true, problem: () => null);
    var opened = false;
    try {
      await _store.writeSpotifyApp(clientId);
      await _store.writePending(signIn.toJson());
      if (isDesktopPlatform) {
        _door = await SignInDoor.open(
          port: Uri.parse(signIn.redirect).port,
          farewell: farewell,
          answer: (uri) {
            if (!signIn.answeredBy(uri)) return false;
            unawaited(finishSpotify(uri));
            return true;
          },
        );
      }
      if (turn != _turn || !ref.mounted) return;
      opened = await ref.read(serviceBrowserProvider)(signIn.page);
    } on Object catch (error) {
      _log.w('Could not open the sign-in page: ${error.runtimeType}');
    }
    if (opened || turn != _turn || !ref.mounted) return;
    await cancelSignIn();
    state = state.copyWith(problem: () => ServiceProblem.unexpected);
  }

  /// Takes the answer of Spotify's page, also after the system has closed the
  /// app in between.
  Future<bool> finishSpotify(Uri answer) async {
    assert(service == LibraryService.spotify);
    final signIn = SpotifySignIn.fromJson(await _store.readPending());
    if (signIn == null || !signIn.answeredBy(answer) || !ref.mounted) {
      return false;
    }
    // A code counts once.
    await _store.writePending(null);
    if (Platform.isIOS) {
      try {
        await closeInAppWebView();
      } on Object {
        // The person has closed it.
      }
    }
    unawaited(_door?.close());
    _door = null;
    if (!ref.mounted) return false;
    final grant = signIn.grant(answer);
    if (grant == null) {
      // The person said no, which is no error.
      state = state.copyWith(waiting: false);
      return false;
    }
    return _connect(
      (web) async => (await requestSpotifySession(
        web,
        clientId: signIn.clientId,
        grant: grant,
      )).toJson(),
    );
  }

  /// Stops waiting for the browser.
  Future<void> cancelSignIn() async {
    await _loading;
    unawaited(_door?.close());
    _door = null;
    await _store.writePending(null);
    if (ref.mounted) state = state.copyWith(waiting: false);
  }

  /// Reads the library again if it is old, as when the Library opens.
  Future<void> refresh() async {
    await _loading;
    if (!ref.mounted || !state.connected) return;
    // A sign-in that has run out asks for the person, not for patience.
    if (state.problem == ServiceProblem.signedOut) return;
    final last = state.library.syncedAt;
    if (last != null && DateTime.now().difference(last) < _fresh) return;
    await sync();
  }

  Future<void> sync() {
    // One begun before a sign-out only winds down.
    if (_sync case final running? when _syncTurn == _turn) return running;
    _syncTurn = _turn;
    late final Future<void> run;
    run = _runSync().whenComplete(() {
      if (identical(_sync, run)) _sync = null;
    });
    return _sync = run;
  }

  Future<void> _runSync() async {
    await _loading;
    final session = _session;
    if (!ref.mounted || !state.connected || session == null) return;
    final turn = _turn;
    bool current() => turn == _turn && ref.mounted;
    state = state.copyWith(
      syncing: true,
      done: 0,
      total: 0,
      problem: () => null,
    );
    ServiceProblem? problem;
    ServiceClient? client;
    try {
      _client = client = _open(session);
      await ServiceLibrarySync(
        service: service,
        client: client,
        collections: ref.read(libraryCollectionsProvider.notifier),
        playlistById: (id) =>
            ref.read(libraryCollectionsProvider).playlistById(id),
        fetchPicture: _fetchPicture,
        now: DateTime.now,
        onProgress: (done, total) {
          if (!current()) throw const _Dropped();
          state = state.copyWith(done: done, total: total);
        },
      ).run(state.library, (library) {
        if (!current()) throw const _Dropped();
        state = state.copyWith(library: library);
      });
    } on ServiceException catch (error) {
      problem = error.problem;
    } on _Dropped {
      return;
    } on Object catch (error) {
      problem = ServiceProblem.unexpected;
      _log.w('Could not read ${service.name}: ${error.runtimeType}');
    } finally {
      client?.close();
      if (current()) {
        _client = null;
        state = state.copyWith(syncing: false, problem: () => problem);
        await _save();
      }
    }
  }

  Future<void> _save() async {
    try {
      await _store.writeLibrary(service, state.library);
    } on Object catch (error) {
      _log.w('Could not keep what ${service.name} listed: $error');
    }
  }

  Future<File?> _fetchPicture(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('https')) return null;
    final web = ref.read(serviceHttpProvider)();
    try {
      final response = await web.send(() => http.Request('GET', uri));
      final bytes = response.bodyBytes;
      if (response.statusCode != 200 ||
          bytes.isEmpty ||
          bytes.length > _largestPicture) {
        return null;
      }
      final folder = await getTemporaryDirectory();
      final file = File(
        p.join(
          folder.path,
          'service_cover_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      return await file.writeAsBytes(bytes);
    } finally {
      web.close();
    }
  }

  /// Makes the Library follow a playlist again that the person deleted.
  Future<void> bringBack(String playlistId) async {
    await _sync;
    if (!ref.mounted) return;
    state = state.copyWith(
      library: state.library.copyWith(
        playlists: [
          for (final row in state.library.playlists)
            if (row.id != playlistId) row,
        ],
      ),
    );
    await sync();
  }

  /// Copies [tracks] to a new private playlist at the service. Tells which
  /// of them it does not have.
  Future<List<Track>> copyPlaylist(String name, List<Track> tracks) async {
    await _loading;
    final session = _session;
    if (session == null || !state.connected) {
      throw const ServiceException(ServiceProblem.signedOut);
    }
    final client = _open(session);
    try {
      final found = await client.find(tracks);
      final songs = [...found.nonNulls];
      if (songs.isNotEmpty) await client.createPlaylist(name, songs);
      return [
        for (final (index, track) in tracks.indexed)
          if (found[index] == null) track,
      ];
    } finally {
      client.close();
    }
  }

  /// Forgets the sign-in and what was read. The playlists it brought stay in
  /// the Library unless [removePlaylists]; those with songs of the person's
  /// own stay in any case.
  Future<void> signOut({required bool removePlaylists}) async {
    await _loading;
    if (!ref.mounted) return;
    _turn++;
    _client?.close();
    await cancelSignIn();
    final library = state.library;
    _session = null;
    state = const ServiceLibraryState(loaded: true);
    await _store.writeAccount(service, null);
    await _store.deleteLibrary(service);
    if (!removePlaylists || !ref.mounted) return;
    final collections = ref.read(libraryCollectionsProvider.notifier);
    await collections.ensurePlaylistLoaded('');
    if (!ref.mounted) return;
    final ids = ServiceLibrarySync.untouched(
      service,
      library.playlists,
      ref.read(libraryCollectionsProvider).playlistById,
    );
    if (ids.isNotEmpty) await collections.deletePlaylists(ids);
  }
}

class _Dropped implements Exception {
  const _Dropped();
}
