import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/song_stream_provider.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/settings_search_catalog.dart';
import 'package:mornye/widgets/stream_failure_notice.dart';

void main() {
  test('songs stream on a tap until the person chooses downloads', () {
    const fresh = AppSettings();
    expect(fresh.songTapMode, AppSettings.songTapStream);
    expect(fresh.streamQualityWifi, AppSettings.streamQualityBest);
    expect(fresh.streamQualityMobile, AppSettings.streamQualityStandard);
    expect(fresh.streamedSongsKept, 1);
    expect(fresh.streamedSongsAhead, 2);

    // Settings from before the choice, or with a value that is gone.
    final old = AppSettings.fromJson(
      {...fresh.toJson()}
        ..remove('songTapMode')
        ..['streamQualityWifi'] = 'gone'
        ..['streamQualityMobile'] = 7
        ..['streamedSongsKept'] = 3
        ..['streamedSongsAhead'] = 9,
    );
    expect(old.songTapMode, AppSettings.songTapStream);
    expect(old.streamQualityWifi, AppSettings.streamQualityBest);
    expect(old.streamQualityMobile, AppSettings.streamQualityStandard);
    expect(old.streamedSongsKept, 1);
    expect(old.streamedSongsAhead, 2);

    final chosen = AppSettings.fromJson(
      fresh
          .copyWith(
            songTapMode: AppSettings.songTapDownload,
            streamQualityWifi: AppSettings.streamQualitySaver,
            streamQualityMobile: AppSettings.streamQualityBest,
            streamedSongsKept: 0,
            streamedSongsAhead: 0,
          )
          .toJson(),
    );
    expect(chosen.songTapMode, AppSettings.songTapDownload);
    expect(chosen.streamQualityWifi, AppSettings.streamQualitySaver);
    expect(chosen.streamQualityMobile, AppSettings.streamQualityBest);
    expect(chosen.streamedSongsKept, 0);
    expect(chosen.streamedSongsAhead, 0);
  });

  test('extensions are asked for a general quality', () {
    expect(streamQualityId(AppSettings.streamQualityBest), '');
    expect(streamQualityId(AppSettings.streamQualityStandard), 'high');
    expect(streamQualityId(AppSettings.streamQualitySaver), 'low');
  });

  test('the settings search finds them on phones only', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    addTearDown(() => debugDesktopPlatformOverride = null);
    for (final desktop in [false, true]) {
      debugDesktopPlatformOverride = desktop;
      final titles = {
        for (final entry in SettingsSearchCatalog(l10n).download) entry.title,
      };
      for (final title in [
        l10n.songTapMode,
        l10n.streamQualityWifi,
        l10n.streamQualityMobile,
        l10n.streamedSongsAhead,
      ]) {
        expect(titles.contains(title), !desktop, reason: title);
      }
    }
  });

  test('each reason a song did not stream has its own words', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    const song = Track(
      id: 'example-1',
      name: 'Example Song',
      artistName: 'Example Artist',
      albumName: 'Example Album',
      duration: 180,
    );
    String text(SongStreamFailure failure, {bool skipped = false}) =>
        streamFailureText(l10n, (
          song: PlayableMedia.streamedFromTrack(song),
          error: SongStreamException(failure, provider: 'example-a'),
          skipped: skipped,
        ), source: 'Example Source');
    final texts = {
      for (final failure in SongStreamFailure.values) failure: text(failure),
    };
    expect(
      {...texts}..remove(SongStreamFailure.cancelled),
      hasLength(texts.values.toSet().length),
    );
    for (final failure in [
      SongStreamFailure.verification,
      SongStreamFailure.signIn,
      SongStreamFailure.rateLimited,
    ]) {
      expect(texts[failure], contains('Example Source'));
    }
    for (final failure in [
      SongStreamFailure.notFound,
      SongStreamFailure.offline,
      SongStreamFailure.other,
    ]) {
      expect(texts[failure], contains('Example Song'));
    }
    expect(
      text(SongStreamFailure.offline, skipped: true),
      endsWith(l10n.streamSkipped),
    );
  });
}
