import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/service_library_covers.dart';
import 'package:mornye/providers/service_library_sync.dart';
import 'package:mornye/services/playlist_cover_art.dart';
import 'package:mornye/services/service_library/apple_music_client.dart';
import 'package:mornye/services/service_library/service_account_store.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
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

/// Draws the covers of playlists that have none at their service.
final servicePlaylistCoverProvider = Provider<DrawPlaylistCover>(
  (_) => drawPlaylistCover,
);

/// Opens Spotify's sign-in page.
final serviceBrowserProvider = Provider<Future<bool> Function(Uri page)>(
  (_) =>
      (page) => launchUrl(
        page,
        // Over the app on a phone, which has to stay awake for the answer.
        mode: Platform.isIOS || Platform.isAndroid
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
      ),
);

/// Lets time pass between two looks at whether the person has said yes.
final serviceWaitProvider = Provider<Future<void> Function(Duration time)>(
  (_) => Future<void>.delayed,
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
    this.byCode = false,
    this.code,
    this.connecting = false,
    this.syncing = false,
    this.step = ServiceStep.playlists,
    this.done = 0,
    this.total = 0,
    this.problem,
    this.status,
  });

  /// Whether the stored sign-in has been read.
  final bool loaded;

  /// Who is signed in; null when nobody is.
  final String? user;
  final ServiceLibrary library;

  /// Whether the service has yet to hear what the person says to the
  /// sign-in.
  final bool waiting;

  /// Whether they say it by entering [code], which takes a moment to come.
  final bool byCode;
  final SpotifyCode? code;
  final bool connecting;
  final bool syncing;

  /// What a sync is reading, and how far it is. The total is 0 while that is
  /// not known.
  final ServiceStep step;
  final int done;
  final int total;

  /// Why the last sign-in or sync failed.
  final ServiceProblem? problem;

  /// The number the service gave [problem], if any.
  final int? status;

  bool get connected => user != null;

  ServiceLibraryState copyWith({
    bool? loaded,
    String? Function()? user,
    ServiceLibrary? library,
    bool? waiting,
    bool? byCode,
    SpotifyCode? code,
    bool? connecting,
    bool? syncing,
    ServiceStep? step,
    int? done,
    int? total,
    ServiceProblem? Function()? problem,
    int? status,
  }) => ServiceLibraryState(
    loaded: loaded ?? this.loaded,
    user: user == null ? this.user : user(),
    library: library ?? this.library,
    waiting: waiting ?? this.waiting,
    byCode: waiting != false && (byCode ?? this.byCode),
    code: waiting == false ? null : code ?? this.code,
    connecting: connecting ?? this.connecting,
    syncing: syncing ?? this.syncing,
    step: step ?? this.step,
    done: done ?? this.done,
    total: total ?? this.total,
    problem: problem == null ? this.problem : problem(),
    status: problem == null ? this.status : status,
  );
}

class ServiceLibraryNotifier extends Notifier<ServiceLibraryState> {
  ServiceLibraryNotifier(this.service);

  final LibraryService service;

  /// How old what was read may be when the Library opens.
  static const _fresh = Duration(hours: 12);
  static const _largestPicture = 12 * 1024 * 1024;

  /// How often a sync puts away what it has, in case the system ends the app.
  static const _saves = Duration(seconds: 20);

  late Future<void> _loading;
  Map<String, dynamic>? _session;

  /// Shared by all that talk to Spotify, as [SpotifyPass] tells.
  SpotifyPass? _pass;
  SignInDoor? _door;

  /// Moves on with every sign-out, so that work begun before it is dropped.
  int _turn = 0;
  ServiceClient? _client;
  Future<void>? _sync;
  int _syncTurn = 0;

  /// Runs while a sync under way puts away what it has.
  Future<void> _saving = Future.value();

  /// Whether the next sync reads only what the last one did not.
  bool _again = false;

  /// Whether covers are being drawn, and whether to look once more then.
  bool _drawing = false;
  bool _drawAgain = false;

  ServiceAccountStore get _store => ref.read(serviceAccountStoreProvider);

  @override
  ServiceLibraryState build() {
    ref.onDispose(() {
      _turn++;
      _client?.close();
      unawaited(_door?.close());
    });
    _loading = _load();
    // A playlist's name is on its cover, and its first song colors it.
    ref.listen(
      libraryCollectionsProvider.select((library) => library.playlists),
      (_, _) => unawaited(_drawCovers()),
    );
    unawaited(_loading.then((_) => _drawCovers()));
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
        final session? => _openSpotify(
          _pass ??= SpotifyPass(
            session,
            onSession: (next) => keep(next.toJson()),
          ),
          connection,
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

  static ServiceClient _openSpotify(SpotifyPass pass, ServiceHttp web) =>
      pass.session.isDesktop
      ? SpotifyLibraryClient(pass, web: web)
      : SpotifyClient(pass, web: web);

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
      _pass = null;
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
    if (problem != null) {
      _session = before;
      _pass = null;
    }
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

  /// The album called [id] as the service listed it. Asks for its songs when
  /// a sync has not come to them.
  Future<ServiceAlbum?> album(String id) async {
    await _loading;
    if (!ref.mounted) return null;
    final album = state.library.albums
        .where((album) => album.id == id)
        .firstOrNull;
    final session = _session;
    if (album == null || album.tracks.isNotEmpty || session == null) {
      return album;
    }
    final turn = _turn;
    ServiceClient? client;
    try {
      client = _open(session);
      final read = (await client.withSongs([album])).firstOrNull;
      if (read == null || read.tracks.isEmpty) return album;
      // A sync under way comes to it by itself, and has a list of its own.
      if (turn == _turn && ref.mounted && !state.syncing) {
        state = state.copyWith(
          library: state.library.copyWith(
            albums: [
              for (final other in state.library.albums)
                if (other.id == id) read else other,
            ],
          ),
        );
        unawaited(_saving = _saving.then((_) => _save()));
      }
      return read;
    } on ServiceException catch (error) {
      _log.w('Could not read an album of ${service.name}: $error');
      return album;
    } finally {
      client?.close();
    }
  }

  Future<String?> spotifyApp() => _store.readSpotifyApp();

  /// The address the person's app at Spotify has to allow.
  static String get spotifyRedirect => isDesktopPlatform
      ? SpotifySignIn.computerRedirect
      : SpotifySignIn.phoneRedirect;

  /// Opens Spotify's sign-in page, for the person's own app when there is a
  /// [clientId]. The answer comes to [finishSpotify]. A browser that brings
  /// it to a port of this device says [farewell] then, and on a phone has a
  /// link [back].
  Future<void> beginSpotify({
    String? clientId,
    required String farewell,
    required String back,
  }) async {
    assert(service == LibraryService.spotify);
    await cancelSignIn();
    if (!ref.mounted) return;
    final turn = _turn;
    bool waiting() => turn == _turn && ref.mounted && state.waiting;
    state = state.copyWith(waiting: true, problem: () => null);
    var opened = false;
    try {
      if (clientId != null) await _store.writeSpotifyApp(clientId);
      var redirect = spotifyRedirect;
      SpotifySignIn? signIn;
      if (clientId == null || isDesktopPlatform) {
        final door = await SignInDoor.open(
          port: clientId == null ? 0 : Uri.parse(redirect).port,
          farewell: farewell,
          back: isDesktopPlatform
              ? null
              : (label: back, uri: Uri.parse(SpotifySignIn.phoneRedirect)),
          answer: (uri) {
            if (signIn?.answeredBy(uri) != true) return false;
            unawaited(finishSpotify(uri));
            return true;
          },
        );
        if (!waiting()) return unawaited(door.close());
        _door = door;
        if (clientId == null) {
          redirect = SpotifySignIn.desktopRedirect(door.port);
        }
      }
      signIn = SpotifySignIn.start(
        clientId: clientId ?? spotifyDesktopApp,
        redirect: redirect,
      );
      await _store.writePending(signIn.toJson());
      if (!waiting()) return;
      opened = await ref.read(serviceBrowserProvider)(signIn.page);
    } on Object catch (error) {
      _log.w('Could not open the sign-in page: ${error.runtimeType}');
    }
    if (opened || !waiting()) return;
    await cancelSignIn();
    if (ref.mounted) {
      state = state.copyWith(problem: () => ServiceProblem.unexpected);
    }
  }

  /// Signs in at Spotify by a code the person enters on any device, for one
  /// without a browser. Ends once they have, or stop it.
  Future<void> connectSpotifyByCode() async {
    assert(service == LibraryService.spotify);
    await cancelSignIn();
    if (!ref.mounted) return;
    state = state.copyWith(waiting: true, byCode: true, problem: () => null);
    final web = ref.read(serviceHttpProvider)();
    SpotifyCode? code;
    // Another sign-in, or none, has another code.
    bool waiting() =>
        ref.mounted && state.waiting && identical(state.code, code);
    try {
      final asked = await SpotifyCode.request(
        web,
        scopes: SpotifySignIn.desktopScopes,
      );
      if (!waiting()) return;
      state = state.copyWith(code: code = asked);
      while (true) {
        await ref.read(serviceWaitProvider)(asked.interval);
        if (!waiting()) return;
        SpotifySession? session;
        try {
          session = await asked.ask(web);
        } on ServiceException catch (error) {
          // The connection may be back before the code has run out.
          if (error.problem != ServiceProblem.offline &&
              error.problem != ServiceProblem.busy) {
            rethrow;
          }
        }
        if (!waiting()) return;
        if (session case final session?) {
          state = state.copyWith(waiting: false);
          await _connect((_) async => session.toJson());
          return;
        }
        if (asked.end.isBefore(DateTime.now())) {
          throw const ServiceException(ServiceProblem.signedOut);
        }
      }
    } on Object catch (error) {
      if (!waiting()) return;
      final problem = error is ServiceException
          ? error.problem
          : ServiceProblem.unexpected;
      // The person said no, or let the code run out.
      final ended = problem == ServiceProblem.signedOut;
      state = state.copyWith(
        waiting: false,
        problem: () => ended ? null : problem,
      );
    } finally {
      web.close();
    }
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
    if (Platform.isIOS || Platform.isAndroid) {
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

  /// Asks once more for the playlists the service failed at.
  Future<void> retry() {
    _again = true;
    return sync();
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
      step: ServiceStep.playlists,
      done: 0,
      total: 0,
      problem: () => null,
    );
    ServiceProblem? problem;
    int? status;
    ServiceClient? client;
    final again = _again;
    _again = false;
    final sinceSave = Stopwatch()..start();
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
        onProgress: (step, done, total) {
          if (!current()) throw const _Dropped();
          state = state.copyWith(step: step, done: done, total: total);
        },
      ).run(state.library, (library) {
        if (!current()) throw const _Dropped();
        state = state.copyWith(library: library);
        if (sinceSave.elapsed < _saves) return;
        sinceSave.reset();
        _saving = _saving.then((_) => current() ? _save() : null);
      }, again: again);
    } on ServiceException catch (error) {
      problem = error.problem;
      status = error.status;
      _log.w('Could not read ${service.name}: $error');
    } on _Dropped {
      return;
    } on Object catch (error) {
      problem = ServiceProblem.unexpected;
      _log.w('Could not read ${service.name}: ${error.runtimeType}');
    } finally {
      client?.close();
      if (current()) {
        _client = null;
        state = state.copyWith(
          syncing: false,
          problem: () => problem,
          status: status,
        );
        await _saving;
        if (current()) await _save();
        unawaited(_drawCovers());
      }
    }
  }

  /// Gives the playlists without a picture at the service a cover. Not while
  /// a sync runs, which has a list of its own and ends with this.
  Future<void> _drawCovers() async {
    _drawAgain = true;
    if (_drawing || !ref.mounted) return;
    _drawing = true;
    final turn = _turn;
    bool on() => ref.mounted && turn == _turn && !state.syncing;
    try {
      while (_drawAgain && on()) {
        _drawAgain = false;
        // The last one given a cover counts as the newest in the Library.
        final rows = [
          for (final row in state.library.playlists.reversed)
            if (row.cover == null) row.id,
        ];
        if (rows.isEmpty) return;
        final collections = ref.read(libraryCollectionsProvider.notifier);
        await collections.ensurePlaylistLoaded('');
        final before = state.library;
        var failed = 0;
        for (final id in rows) {
          if (!on() || failed == 3) break;
          if (!await _drawCover(id, collections)) failed++;
        }
        if (on() && !identical(before, state.library)) {
          await (_saving = _saving.then((_) => _save()));
        }
        if (failed == 3) return;
      }
    } on Object catch (error) {
      if (ref.mounted) {
        _log.w('Could not give a playlist its cover: ${error.runtimeType}');
      }
    } finally {
      _drawing = false;
    }
  }

  /// False when the cover playlist [id] needs could not be drawn.
  Future<bool> _drawCover(
    String id,
    LibraryCollectionsNotifier collections,
  ) async {
    final row = state.library.playlists
        .where((row) => row.id == id)
        .firstOrNull;
    final playlist = ref
        .read(libraryCollectionsProvider)
        .playlistById(service.localPlaylistId(id));
    final need = row == null ? null : ServicePlaylistCovers.need(row, playlist);
    if (need == null || playlist == null) return true;
    if (need.fileName case final fileName?) {
      final draw = ref.read(servicePlaylistCoverProvider);
      final file = await draw(playlist.name, playlist.firstSongCover);
      if (file == null) return false;
      try {
        await collections.setPlaylistCover(
          playlist.id,
          file.path,
          fileName: fileName,
        );
      } finally {
        try {
          await file.delete();
        } on FileSystemException {
          // The system clears its folder for such files.
        }
      }
    }
    if (!ref.mounted || state.syncing) return true;
    state = state.copyWith(
      library: state.library.copyWith(
        playlists: [
          for (final row in state.library.playlists)
            if (row.id == id)
              row.copyWith(shownCover: () => ServicePlaylistCovers.mark)
            else
              row,
        ],
      ),
    );
    return true;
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
    await retry();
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
    _pass = null;
    state = const ServiceLibraryState(loaded: true);
    await _store.writeAccount(service, null);
    await _saving;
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
