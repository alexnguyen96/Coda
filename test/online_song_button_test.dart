import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/download_item.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/online_song_button.dart';

import 'support/fixed_settings.dart';
import 'support/tooltip_finder.dart';

const _song = Track(
  id: 'example-1',
  name: 'Example Song',
  artistName: 'Example Artist',
  albumName: 'Example Album',
  duration: 180,
);

class _Queue extends DownloadQueueNotifier {
  _Queue(this.status);

  final DownloadStatus? status;
  final asked = <String>[];

  @override
  DownloadQueueState build() => const DownloadQueueState().copyWith(
    items: [
      if (status case final status?)
        DownloadItem(
          id: 'job',
          track: _song,
          service: 'example-a',
          status: status,
          progress: 0.4,
          createdAt: DateTime(2026),
        ),
    ],
  );

  @override
  void dismissItem(String id) => asked.add('dismiss $id');

  @override
  Future<void> retryItem(String id) async => asked.add('retry $id');
}

Future<_Queue> _pump(
  WidgetTester tester, {
  required bool downloads,
  bool saved = false,
  bool inLibrary = false,
  bool mornye = false,
  String? player,
  DownloadStatus? status,
  VoidCallback? onPlay,
  VoidCallback? onDownload,
}) async {
  final queue = _Queue(status);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsProvider.overrideWith(
          () => FixedSettingsNotifier(
            AppSettings(
              playerMode: player ?? const AppSettings().playerMode,
              songTapMode: downloads
                  ? AppSettings.songTapDownload
                  : AppSettings.songTapStream,
            ),
          ),
        ),
        downloadQueueProvider.overrideWith(() => queue),
        currentMediaItemProvider.overrideWithBuild(
          (ref, notifier) => Stream.value(null),
        ),
      ],
      child: MaterialApp(
        theme: mornye ? MornyeTheme.build(Brightness.dark) : AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: OnlineSongButton(
            track: _song,
            saved: saved,
            inLibrary: inLibrary,
            onPlay: onPlay,
            onDownload: onDownload,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return queue;
}

void main() {
  setUp(() => debugDesktopPlatformOverride = false);
  tearDown(() => debugDesktopPlatformOverride = null);

  for (final mornye in [false, true]) {
    final design = mornye ? 'Mornye' : 'Material';

    testWidgets('streaming: only a saved song offers its download ($design)', (
      tester,
    ) async {
      var downloads = 0;
      await _pump(tester, downloads: false, mornye: mornye);
      expect(find.byType(Tooltip), findsNothing);

      await _pump(
        tester,
        downloads: false,
        saved: true,
        mornye: mornye,
        onDownload: () => downloads++,
      );
      expect(findByTooltip('Play'), findsNothing);
      await tester.tap(findByTooltip('Download'));
      expect(downloads, 1);

      // Once it is here there is nothing to download.
      await _pump(
        tester,
        downloads: false,
        saved: true,
        inLibrary: true,
        mornye: mornye,
      );
      expect(find.byType(Tooltip), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('download mode: the button plays the song ($design)', (
      tester,
    ) async {
      var plays = 0;
      await _pump(
        tester,
        downloads: true,
        mornye: mornye,
        onPlay: () => plays++,
      );
      expect(findByTooltip('Download'), findsNothing);
      await tester.tap(findByTooltip('Play'));
      expect(plays, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a download under way or failed shows on any song', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    var queue = await _pump(
      tester,
      downloads: false,
      status: DownloadStatus.downloading,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(findByTooltip(l10n.desktopDownloadsCancel));
    expect(queue.asked, ['dismiss job']);

    queue = await _pump(
      tester,
      downloads: false,
      status: DownloadStatus.failed,
    );
    await tester.tap(findByTooltip(l10n.dialogRetry));
    expect(queue.asked, ['retry job']);

    await _pump(
      tester,
      downloads: false,
      saved: true,
      status: DownloadStatus.completed,
    );
    expect(find.byType(Tooltip), findsNothing);
  });

  testWidgets('nothing shows where songs cannot stream', (tester) async {
    for (final downloads in [false, true]) {
      await _pump(
        tester,
        downloads: downloads,
        saved: true,
        player: 'external',
      );
      expect(find.byType(Tooltip), findsNothing);
      debugDesktopPlatformOverride = true;
      await _pump(tester, downloads: downloads, saved: true);
      expect(find.byType(Tooltip), findsNothing);
      debugDesktopPlatformOverride = false;
    }
  });
}
