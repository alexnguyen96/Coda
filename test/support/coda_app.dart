import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/app.dart' show appScrollBehavior;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/explore_provider.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/local_library_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/recent_access_provider.dart';
import 'package:mornye/providers/repo_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/system_volume_provider.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/routes/now_playing_route.dart';
import 'package:mornye/screens/main_shell.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/services/music_player_service.dart' show SleepTimerMode;
import 'package:mornye/services/remote_playback.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/love_controls.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/coda/coda_status_strip.dart';
import 'package:mornye/widgets/paper_gray.dart';
import 'package:mornye/widgets/desktop/desktop_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sets up the platform around [pumpCoda]; call it once in `main`.
void setUpCoda() {
  const backend = MethodChannel('com.zarz.mornye/backend');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late SchedulingStrategy schedulingStrategy;
  setUp(() {
    schedulingStrategy = SchedulerBinding.instance.schedulingStrategy;
    SchedulerBinding.instance.schedulingStrategy =
        ({required priority, required scheduler}) => true;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(backend, (_) async => null);
    debugDesktopPlatformOverride = false;
    desktopSidebarLink.value = null;
    Corners.small = true;
    LoveControls.shown = false;
  });
  tearDown(() {
    Corners.small = false;
    LoveControls.shown = true;
    SchedulerBinding.instance.schedulingStrategy = schedulingStrategy;
    messenger.setMockMethodCallHandler(backend, null);
    debugDesktopPlatformOverride = null;
    desktopSidebarLink.value = null;
  });
}

const codaTestSettings = AppSettings(
  searchProvider: 'example',
  hasSearchedBefore: true,
);

/// A phone the size of an iPhone 6s Plus or 14, with its bars.
const codaPhone = Size(390, 844);

/// The Mudita Kompakt's 800 x 480 screen at its own density.
const codaKompakt = Size(320, 533);

/// Pumps [home], or the whole shell without one, in the Coda style.
Future<void> pumpCoda(
  WidgetTester tester, {
  Widget? home,
  Brightness brightness = Brightness.light,
  bool paper = false,
  bool keepPlayerColor = false,

  /// Shows [home] as an open player, which the status strip follows.
  bool playerOpen = false,
  Size size = codaPhone,
  double pixelRatio = 1,
  double textScale = 1,
  bool disableAnimations = false,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 20),
  AppSettings settings = codaTestSettings,
  MediaItem? item,
  List<MediaItem> queue = const [],
  bool playing = true,
  Stream<double>? volume,
  ExploreState explore = const ExploreState(),
  LibraryCollectionsState? collections,

  /// The provider Search looks in; none by default.
  List<Extension> searchWith = const [],
  RecentAccessState recent = const RecentAccessState(isLoaded: true),
  MusicPlayerController? controller,
  List<Override> overrides = const [],
  Key? capture,
}) async {
  tester.view.physicalSize = size * pixelRatio;
  tester.view.devicePixelRatio = pixelRatio;
  tester.view.padding = FakeViewPadding(
    top: padding.top * pixelRatio,
    bottom: padding.bottom * pixelRatio,
  );
  tester.view.viewPadding = tester.view.padding;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [GoRoute(path: '/', builder: (_, _) => home ?? const MainShell())],
  );
  addTearDown(router.dispose);
  NowPlayingRoute.openProgress.value = playerOpen ? 1 : 0;
  addTearDown(() => NowPlayingRoute.openProgress.value = 0);
  final theme = MornyeTheme.build(
    paper ? Brightness.light : brightness,
    accent: MornyeAccent.pink,
    coda: true,
    paper: paper,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(settings),
        settingsProvider.overrideWith(CodaTestSettings.new),
        extensionProvider.overrideWith(() => _Extensions(searchWith)),
        exploreProvider.overrideWith(() => _Explore(explore)),
        downloadHistoryProvider.overrideWith(_History.new),
        recentAccessProvider.overrideWith(() => _Recent(recent)),
        localLibraryProvider.overrideWith(_Local.new),
        libraryCollectionsProvider.overrideWith(
          () => _Collections(
            collections ?? LibraryCollectionsState(isLoaded: true),
          ),
        ),
        repoProvider.overrideWith(_Repo.new),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(item),
        ),
        playbackStateProvider.overrideWith(
          (ref) => Stream.value(
            PlaybackState(
              playing: playing,
              processingState: AudioProcessingState.ready,
            ),
          ),
        ),
        playbackPositionProvider.overrideWith(
          (ref) => const Duration(minutes: 1, seconds: 12),
        ),
        playQueueProvider.overrideWith(
          (ref) => Stream.value(queue.isEmpty ? [?item] : queue),
        ),
        musicPlayerControllerProvider.overrideWithValue(
          controller ?? CodaTestController(),
        ),
        themeProvider.overrideWithBuild(
          (ref, notifier) => ThemeSettings(
            style: AppThemeStyle.coda,
            paperMode: paper,
            keepPlayerColor: keepPlayerColor,
          ),
        ),
        systemVolumeProvider.overrideWith((ref) => volume ?? Stream.value(0.5)),
        ...overrides,
      ],
      child: RepaintBoundary(
        key: capture,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: theme,
          scrollBehavior: appScrollBehavior(
            disableOverscrollEffects: false,
            paper: paper,
          ),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: disableAnimations || paper,
              highContrast: paper,
            ),
            child: PaperGray(
              on: paper,
              child: CodaStatusStrip(
                child: AppScaffoldMessenger(child: child!),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settleCoda(tester);
}

Future<void> settleCoda(WidgetTester tester, [int frames = 30]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

MediaItem codaSong({
  String id = 'song',
  String title = 'Style',
  String artist = 'Taylor Swift',
  String album = '1989',
  Uri? art,
  Map<String, dynamic> extras = const {},
}) => MediaItem(
  id: id,
  title: title,
  artist: artist,
  album: album,
  duration: const Duration(minutes: 3, seconds: 51),
  artUri: art,
  extras: {'source': 'content://library/$id.flac', ...extras},
);

/// Records the transport calls it gets.
class CodaTestController implements MusicPlayerController {
  final calls = <String>[];

  @override
  Future<void> togglePlayPause(bool playing) async => calls.add('toggle');

  @override
  Future<void> next() async => calls.add('next');

  @override
  Future<void> previous() async => calls.add('previous');

  @override
  RemotePlayback? get pickTarget => null;

  @override
  SleepTimerMode get sleepTimerMode => SleepTimerMode.off;

  @override
  bool get sleepAtEndOfSong => false;

  @override
  DateTime? get sleepTimerEndsAt => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class CodaTestSettings extends SettingsNotifier {
  @override
  AppSettings build() => ref.read(initialSettingsProvider);
}

class _Extensions extends ExtensionNotifier {
  _Extensions(this.installed);

  final List<Extension> installed;

  @override
  ExtensionState build() =>
      ExtensionState(isInitialized: true, extensions: installed);
}

class _Explore extends ExploreNotifier {
  _Explore(this.initial);

  final ExploreState initial;

  @override
  ExploreState build() => initial;
}

/// Has no files.
class _History extends DownloadHistoryNotifier {
  @override
  DownloadHistoryState build() => DownloadHistoryState(loadedIndexVersion: 1);

  @override
  Future<DownloadHistoryItem?> getBySpotifyIdAsync(String spotifyId) async =>
      null;

  @override
  Future<DownloadHistoryItem?> getByIsrcAsync(String isrc) async => null;

  @override
  Future<DownloadHistoryItem?> findByTrackAndArtistAsync(
    String trackName,
    String artistName,
  ) async => null;
}

class _Recent extends RecentAccessNotifier {
  _Recent(this.initial);

  final RecentAccessState initial;

  @override
  RecentAccessState build() => initial;
}

class _Local extends LocalLibraryNotifier {
  @override
  LocalLibraryState build() => LocalLibraryState();
}

class _Collections extends LibraryCollectionsNotifier {
  _Collections(this.initial);

  final LibraryCollectionsState initial;

  @override
  LibraryCollectionsState build() => initial;
}

class _Repo extends RepoNotifier {
  @override
  RepoState build() => const RepoState(isInitialized: true);

  @override
  Future<void> initialize(String cacheDir) async {}
}
