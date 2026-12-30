import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/models/home_layout.dart';
import 'package:mornye/models/home_listener.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/love_controls.dart';

/// Which sections a style's Home has, and how a move among them is saved.
@immutable
class HomeArrangement {
  const HomeArrangement({
    required this.mornye,
    required this.stage,
    required this.player,
    required this.radio,
    this.coda = false,
  });

  final bool mornye;

  /// The Coda style, whose Home has the listening sections.
  final bool coda;

  /// Home leads with the stage of Top Picks: the Material Home anywhere but
  /// on TV.
  final bool stage;

  /// The built-in player is in use, and the Radio tab is on.
  final bool player;
  final bool radio;

  bool available(HomeSection section) => section.availableIn(
    mornye: mornye,
    coda: coda,
    player: player,
    radio: radio,
    desktop: isDesktopPlatform,
    ios: defaultTargetPlatform == TargetPlatform.iOS,
  );

  /// A computer keeps the Shortcuts beside the greeting, where they are only
  /// shown or hidden.
  bool get keepsShortcuts => isDesktopPlatform && !mornye;

  List<HomeSection> sectionsOf(HomeLayout layout) =>
      stage ? layout.stageSections : layout.sections;

  /// The sections that take a place in the list of [layout]. Continue
  /// listening is one of the Top Picks while they show.
  List<HomeSection> listed(HomeLayout layout) => [
    for (final section in sectionsOf(layout))
      if (_movable(layout, section)) section,
  ];

  bool _movable(HomeLayout layout, HomeSection section) =>
      available(section) &&
      !(keepsShortcuts && section == HomeSection.shortcuts) &&
      !(stage &&
          section == HomeSection.continueListening &&
          layout.shows(HomeSection.mixes));

  /// [layout] with its listed sections in the order of [listed]. The other
  /// style's sections keep their places in the saved order.
  HomeLayout arranged(HomeLayout layout, List<HomeSection> listed) {
    var next = 0;
    final order = [
      for (final section in sectionsOf(layout))
        _movable(layout, section) ? listed[next++] : section,
    ];
    return stage ? layout.withStageOrder(order) : layout.withOrder(order);
  }

  @override
  bool operator ==(Object other) =>
      other is HomeArrangement &&
      mornye == other.mornye &&
      coda == other.coda &&
      stage == other.stage &&
      player == other.player &&
      radio == other.radio;

  @override
  int get hashCode => Object.hash(mornye, coda, stage, player, radio);
}

/// [stage] as in [HomeArrangement.stage]: the mixes then are the Top Picks.
String homeSectionName(
  AppLocalizations l10n,
  HomeSection section, {
  bool stage = false,
}) => switch (section) {
  HomeSection.mixes when stage => l10n.homeTopPicks,
  HomeSection.downloads => l10n.libraryDownloads,
  HomeSection.topPicks => l10n.homeTopPicks,
  HomeSection.recentlyPlayed => l10n.homeRecentlyPlayed,
  HomeSection.continueListening => l10n.homeContinueListening,
  HomeSection.spokenContinue => l10n.homeSectionSpokenContinue,
  HomeSection.newEpisodes => l10n.homeSectionNewEpisodes,
  HomeSection.stations => l10n.homeSectionStations,
  HomeSection.friends => l10n.friends,
  HomeSection.extensionBlocks => l10n.extensionMenu,
  HomeSection.quickPlay => l10n.homeQuickPlay,
  HomeSection.shortcuts => l10n.homeShortcuts,
  HomeSection.pins => l10n.homePinned,
  HomeSection.link => l10n.homeSectionLink,
  HomeSection.hiRes => l10n.homeHiResInYourLibrary,
  HomeSection.mixes => l10n.homeMixesForYou,
  HomeSection.recentlyAdded => l10n.homeRecentlyAdded,
  HomeSection.unfinished => l10n.homeUnfinishedTitle,
  HomeSection.recommended => l10n.homeRecommendedForYou,
  HomeSection.newReleases => l10n.weeklyReleases,
  HomeSection.onRepeat => l10n.homeOnRepeat,
  HomeSection.lastfmAlbums => l10n.homeLastfmAlbums,
  HomeSection.lastfmArtists => l10n.homeLastfmArtists,
  HomeSection.lastfmSongs => l10n.homeLastfmSongs,
  HomeSection.lastfmReleases => l10n.homeLastfmReleases,
  HomeSection.lastfmRecent => l10n.homeLastfmRecent,
  HomeSection.lastfmBlast => l10n.homeLastfmBlast,
  HomeSection.lastfmTopAlbums => l10n.homeLastfmTopAlbums,
  HomeSection.lastfmTopArtists => l10n.homeLastfmTopArtists,
  HomeSection.lastfmTopSongs => l10n.homeLastfmTopSongs,
  HomeSection.lastfmCharts => l10n.homeLastfmCharts,
};

/// One line on what [section] shows, for the page that arranges Home.
/// [pinsApart] when the style has its own Pinned section; [stage] as in
/// [homeSectionName].
String homeSectionAbout(
  AppLocalizations l10n,
  HomeSection section, {
  bool pinsApart = false,
  bool stage = false,
}) => switch (section) {
  HomeSection.mixes when stage && LoveControls.shown =>
    l10n.homeSectionAboutComputerPicks,
  HomeSection.downloads => l10n.homeSectionAboutDownloads,
  HomeSection.topPicks => l10n.homeSectionAboutTopPicks,
  HomeSection.recentlyPlayed => l10n.homeSectionAboutRecentlyPlayed,
  HomeSection.continueListening => l10n.appearanceContinueListeningSubtitle,
  HomeSection.spokenContinue => l10n.homeSectionAboutSpokenContinue,
  HomeSection.newEpisodes => l10n.homeSectionAboutNewEpisodes,
  HomeSection.stations => l10n.homeSectionAboutStations,
  HomeSection.friends => l10n.homeSectionAboutFriends,
  HomeSection.extensionBlocks => l10n.homeSectionAboutExtensionBlocks,
  HomeSection.quickPlay => l10n.homeSectionAboutQuickPlay,
  HomeSection.shortcuts =>
    pinsApart
        ? l10n.homeSectionAboutShortcutsNoPins
        : l10n.homeSectionAboutShortcuts,
  HomeSection.pins => l10n.homeSectionAboutPins,
  HomeSection.link => l10n.homeSectionAboutLink,
  HomeSection.hiRes => l10n.homeSectionAboutHiRes,
  HomeSection.mixes => l10n.homeSectionAboutMixes,
  HomeSection.recentlyAdded => l10n.homeSectionAboutRecentlyAdded,
  HomeSection.unfinished => l10n.homeSectionAboutUnfinished,
  HomeSection.recommended => l10n.appearanceRecommendationsSubtitle,
  HomeSection.newReleases =>
    LoveControls.shown
        ? l10n.homeSectionAboutNewReleases
        : l10n.homeSectionAboutLibraryReleases,
  HomeSection.onRepeat => l10n.homeSectionAboutOnRepeat,
  HomeSection.lastfmAlbums => l10n.homeSectionAboutLastfmAlbums,
  HomeSection.lastfmArtists => l10n.homeSectionAboutLastfmArtists,
  HomeSection.lastfmSongs => l10n.homeSectionAboutLastfmSongs,
  HomeSection.lastfmReleases => l10n.homeSectionAboutLastfmReleases,
  HomeSection.lastfmRecent => l10n.homeSectionAboutLastfmRecent,
  HomeSection.lastfmBlast => l10n.homeSectionAboutLastfmBlast,
  HomeSection.lastfmTopAlbums => l10n.homeSectionAboutLastfmTopAlbums,
  HomeSection.lastfmTopArtists => l10n.homeSectionAboutLastfmTopArtists,
  HomeSection.lastfmTopSongs => l10n.homeSectionAboutLastfmTopSongs,
  HomeSection.lastfmCharts => l10n.homeSectionAboutLastfmCharts,
};

/// Who [section] comes from, as the page that arranges Home names it.
/// [listening] is the service that fills the listening shelves; null while
/// none is connected.
String homeSourceName(
  AppLocalizations l10n,
  HomeSection section, {
  ListeningSource? listening,
}) => switch (section.source) {
  HomeSource.lastfm => listening?.label ?? l10n.homeSourceListening,
  HomeSource.mornye => 'Mornye',
  HomeSource.extensions => l10n.homeSourceExtensions,
  HomeSource.friends => LibraryService.spotify.label,
};

IconData homeSectionIcon(HomeSection section, {bool stage = false}) =>
    switch (section) {
      HomeSection.mixes when stage => homeSectionIcon(HomeSection.topPicks),
      HomeSection.downloads => Icons.download_outlined,
      HomeSection.topPicks => Icons.auto_awesome_mosaic_outlined,
      HomeSection.recentlyPlayed => Icons.history,
      HomeSection.continueListening => Icons.play_circle_outline,
      HomeSection.spokenContinue => Icons.headphones_outlined,
      HomeSection.newEpisodes => Icons.podcasts,
      HomeSection.stations => Icons.radio_outlined,
      HomeSection.friends => Icons.people_outline,
      HomeSection.extensionBlocks => Icons.extension_outlined,
      HomeSection.quickPlay => Icons.grid_view,
      HomeSection.shortcuts => Icons.apps,
      HomeSection.pins => Icons.push_pin_outlined,
      HomeSection.link => Icons.devices_outlined,
      HomeSection.hiRes => Icons.high_quality_outlined,
      HomeSection.mixes => Icons.queue_music,
      HomeSection.recentlyAdded => Icons.library_add_outlined,
      HomeSection.unfinished => Icons.checklist,
      HomeSection.recommended => Icons.auto_awesome_outlined,
      HomeSection.newReleases => Icons.new_releases_outlined,
      HomeSection.onRepeat => Icons.repeat,
      HomeSection.lastfmAlbums => Icons.album_outlined,
      HomeSection.lastfmArtists => Icons.people_outline,
      HomeSection.lastfmSongs => Icons.auto_awesome_outlined,
      HomeSection.lastfmReleases => Icons.new_releases_outlined,
      HomeSection.lastfmRecent => Icons.history,
      HomeSection.lastfmBlast => Icons.restore,
      HomeSection.lastfmTopAlbums => Icons.album_outlined,
      HomeSection.lastfmTopArtists => Icons.person_outline,
      HomeSection.lastfmTopSongs => Icons.bar_chart,
      HomeSection.lastfmCharts => Icons.trending_up,
    };
