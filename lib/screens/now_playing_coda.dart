// The extension calls the state's own setState.
// ignore_for_file: invalid_use_of_protected_member

part of 'now_playing_screen.dart';

/// Coda's phone player. Its parts are those of the Mornye player; the page
/// they sit on starts under the status bar and follows the app's theme.
extension _CodaPlayer on _NowPlayingScreenState {
  Widget _buildCodaPlayer(BuildContext context, MediaItem mediaItem) {
    final appTheme = Theme.of(context);
    final wash = watchCodaWash(context, ref);
    // Text and glyphs take the cover's hue; the tint stays the app's.
    final colorScheme = appTheme.colorScheme.copyWith(
      onSurface: wash.ink,
      onSurfaceVariant: wash.dim,
    );
    final theme = appTheme.copyWith(
      colorScheme: colorScheme,
      iconTheme: appTheme.iconTheme.copyWith(color: wash.ink),
      textTheme: appTheme.textTheme.apply(
        bodyColor: wash.ink,
        displayColor: wash.ink,
      ),
    );
    final dark = colorScheme.brightness == Brightness.dark;
    final kind = mediaKindOf(mediaItem);
    final artUri = mediaItem.artUri?.toString();
    final motionSong = (
      album: mediaItem.album ?? '',
      artist: mediaItem.artist ?? '',
      source: mediaItem.extras?['source']?.toString() ?? '',
    );
    final motion = mediaItem.extras?['trackArtwork'] == true
        ? (artwork: _shownMotion(null), resolving: false)
        : _watchShownMotion(context, ref, motionSong);
    final motionArtwork = motion.artwork;
    final coverMayFill =
        motionArtwork != null &&
        !_landscape &&
        kind.isSong &&
        _currentPage == 0 &&
        ref.watch(settingsProvider.select((s) => s.fullScreenMotionArtwork));
    if (coverMayFill != _coverMayFill) {
      _coverMayFill = coverMayFill;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _coverControls.refresh();
      });
    }
    final coverFills = _coverFills;
    final hideStatusBar =
        coverFills &&
        ref.watch(
          settingsProvider.select((s) => s.hideStatusBarInFullScreenMotion),
        );
    if (hideStatusBar != _statusBarHidden) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncStatusBar(hideStatusBar);
      });
    }

    Widget artwork({bool onPage = true}) => MornyePlayerArtwork(
      mediaItem: mediaItem,
      videoUrl: motionArtwork?.source,
      resolvingVideo: motion.resolving,
      crossfade: onPage ? mornyePlayerPanelMotion(context) : null,
      onError: () {
        if (mounted && _failedMotionSource != motionArtwork?.source) {
          setState(() => _failedMotionSource = motionArtwork?.source);
        }
      },
    );
    final contentOpacity = _landArtwork(
      context,
      mediaItem,
      artwork: artwork,
      plays: motionArtwork != null,
    );

    final lyrics = switch (kind) {
      _ when kind.isSpoken && _currentPage == 1 => PlayerTranscript(
        seekPreview: _seekPreview,
        colorScheme: colorScheme,
      ),
      _ when kind.isSong => _lyricsSection(
        colorScheme,
        isActive: _currentPage == 1,
        showOptions: false,
      ),
      _ => const SizedBox.shrink(),
    };
    final player = Scaffold(
      backgroundColor: Colors.transparent,
      body: FadeTransition(
        opacity: contentOpacity,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              PlayerNextArtworkPrewarmer(
                coverWidth: PlayerArtwork.transitionCacheWidth(context),
                motion: true,
              ),
              Expanded(
                child: NotificationListener<ScrollUpdateNotification>(
                  onNotification: _onLyricsScroll,
                  child: CodaPlayerLayout(
                    mediaItem: mediaItem,
                    metadata: _trackMetadata,
                    seekPreview: _seekPreview,
                    colorScheme: colorScheme,
                    page: _currentPage,
                    landscape: _landscape,
                    artwork: artwork(),
                    expandedArtworkKey: _expandedArtworkKey,
                    compactArtworkKey: _compactArtworkKey,
                    lyrics: lyrics,
                    lyricsOptions: kind.isSong
                        ? _lyricsOptionsButton(colorScheme)
                        : kind.isSpoken
                        ? _transcriptOptionsButton(colorScheme)
                        : null,
                    controlsHidden: _lyricsControlsHidden,
                    coverFills: coverFills,
                    coverBar: _codaCoverBar(context, mediaItem),
                    footer: _codaFooter(context, mediaItem, colorScheme),
                    onCoverTap: coverMayFill ? _coverControls.toggle : null,
                    onPageChanged: _setMornyePage,
                    onMinimize: _minimize,
                    onOpenAlbum: _openPlayingCollection,
                    onOpenArtist: _openPlayingArtistAt,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final icons = dark ? Brightness.light : Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
        statusBarIconBrightness: icons,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: icons,
        systemNavigationBarContrastEnforced: false,
      ),
      child: HeroMode(
        enabled: false,
        child: Theme(
          data: theme,
          child: Column(
            children: [
              // The player stops under the status bar. CodaStatusStrip
              // stands there over the app; paper has the bare page.
              SizedBox(
                key: const ValueKey('coda-status-band'),
                height: MediaQuery.paddingOf(context).top,
                width: double.infinity,
                child: context.isPaper
                    ? ColoredBox(color: theme.scaffoldBackgroundColor)
                    : null,
              ),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CodaPlayerBackdrop(artUri: artUri),
                        _lyricsPointerListener(player),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Gives the route the artwork to fly down to the mini player, and returns
  /// the opacity the page has meanwhile.
  Animation<double> _landArtwork(
    BuildContext context,
    MediaItem mediaItem, {
    required Widget Function({bool onPage}) artwork,
    required bool plays,
  }) {
    final route = NowPlayingRoute.routeOf(context);
    if (_artworkRoute != route) {
      _artworkRoute?.readArtwork = null;
      _artworkRoute = null;
    }
    if (route is! NowPlayingRoute) return kAlwaysCompleteAnimation;
    final theme = Theme.of(context);
    _artworkRoute = route;
    route.readArtwork = () {
      final compact = !_landscape && _currentPage != 0;
      final box = (compact ? _compactArtworkKey : _expandedArtworkKey)
          .currentContext
          ?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return null;
      final overlay = route.navigator?.overlay?.context.findRenderObject();
      final still = PlayerArtwork(
        artUri: mediaItem.artUri?.toString(),
        colorScheme: theme.colorScheme,
        cacheWidth: PlayerArtwork.transitionCacheWidth(context),
      );
      final pagePlays = !compact && plays;
      final barPlays =
          plays &&
          mediaKindOf(mediaItem).isSong &&
          ref.read(miniPlayerMotionCoverProvider);
      final cover = compact ? still : artwork(onPage: false);
      return (
        bounds: MatrixUtils.transformRect(
          box.getTransformTo(overlay),
          Offset.zero & box.size,
        ),
        fullBleed: false,
        child: Theme(
          data: theme,
          child: pagePlays == barPlays
              ? cover
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    cover,
                    FadeTransition(
                      key: const ValueKey('player-landing-cover-turn'),
                      opacity: route.landingProgress.drive(
                        _NowPlayingScreenState._landingCoverTurn,
                      ),
                      child: barPlays ? artwork(onPage: false) : still,
                    ),
                  ],
                ),
        ),
      );
    };
    return route.handoffContentOpacity;
  }

  /// The name of a song leads straight to its album, an episode's to its
  /// show and a book file's to its book.
  Future<void> _openPlayingCollection(MediaItem mediaItem) async {
    _coverControls.show();
    switch (mediaKindOf(mediaItem)) {
      case MediaKind.episode:
        await openPlayerShow(context, ref, mediaItem);
      case MediaKind.book:
        openPlayerBook(context, ref, mediaItem);
      case MediaKind.radio:
        return;
      case MediaKind.song:
        await _goToCurrentAlbum(
          mediaItem: mediaItem,
          source: mediaItem.extras?['source']?.toString() ?? '',
        );
    }
  }

  Future<void> _openPlayingArtistAt(MediaItem mediaItem, int place) {
    _coverControls.show();
    return openPlayingArtist(context, ref, mediaItem, place: place);
  }

  /// The song's bar over an animated cover that fills the player, white on a
  /// shade of its own.
  Widget _codaCoverBar(BuildContext context, MediaItem mediaItem) {
    final dark = MornyeTheme.fromContext(context, brightness: Brightness.dark);
    return Theme(
      data: dark,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00000000), Color(0xb3000000)],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 40),
            child: MornyeFullScreenCoverBar(
              mediaItem: mediaItem,
              metadata: _trackMetadata,
              seekPreview: _seekPreview,
              colorScheme: dark.colorScheme,
              onShowControls: _coverControls.toggle,
              onOpenLyrics: () => _setMornyePage(1),
              onTrackNavigation: (_, item) => _openPlayingCollection(item),
              onOpenArtist: _openPlayingArtistAt,
            ),
          ),
        ),
      ),
    );
  }

  /// Menu, output and queue, where Apple Music keeps its three buttons, over
  /// the name of what plays and where from.
  Widget _codaFooter(
    BuildContext context,
    MediaItem mediaItem,
    ColorScheme colorScheme,
  ) {
    final paper = context.isPaper;
    final soft = colorScheme.onSurface.withValues(alpha: paper ? 1 : 0.5);
    final queueOpen = _currentPage == 2;
    final roomy = MediaQuery.sizeOf(context).height >= 560;
    final label = Theme.of(
      context,
    ).textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant);
    final devices = ref.watch(linkPhoneClientProvider) != null;
    return PlayerQueueSwipeRegion(
      onOpenQueue: () => _setMornyePage(2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CodaPlacedRow(
            key: const ValueKey('coda-player-footer'),
            height: 48,
            // Where Apple Music has its three buttons at the bottom.
            centers: [0.242, 0.5, if (devices) 0.629, 0.758],
            children: [
              Builder(
                builder: (button) => IconButton(
                  key: const ValueKey('coda-player-menu'),
                  tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
                  color: soft,
                  icon: const AppIcon(CupertinoIcons.ellipsis),
                  onPressed: () => _showMoreActions(
                    context: button,
                    mediaItem: mediaItem,
                    source: mediaItem.extras?['source']?.toString() ?? '',
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              AudioOutputButton(
                color: soft,
                onPickerChanged: (open) {
                  if (!mounted) return;
                  setState(() => _audioOutputOpen = open);
                  _scheduleLyricsControlsHide();
                  if (!open) _coverControls.restart();
                },
              ),
              if (devices) LinkDevicesButton(color: soft),
              IconButton(
                key: const ValueKey('coda-player-queue'),
                tooltip: context.l10n.nowPlayingUpNext,
                isSelected: queueOpen,
                color: queueOpen ? colorScheme.surface : soft,
                style: IconButton.styleFrom(
                  backgroundColor: queueOpen ? soft : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  minimumSize: const Size(40, 32),
                  maximumSize: const Size(44, 32),
                  padding: EdgeInsets.zero,
                ),
                icon: const AppIcon(CupertinoIcons.list_bullet),
                onPressed: () => _setMornyePage(queueOpen ? 0 : 2),
              ),
            ],
          ),
          if (roomy)
            SizedBox(
              key: const ValueKey('link-playing-on-row'),
              height: 26,
              child: Center(
                child: LinkPlayingOnLabel(
                  color: colorScheme.primary,
                  height: 26,
                  idle: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: PlaybackRouteLabel(
                      color: colorScheme.onSurfaceVariant,
                      style: label,
                      glyphSize: 13,
                      idle: PlaybackSourceLabel(
                        item: mediaItem,
                        color: colorScheme.onSurfaceVariant,
                        style: label,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            LinkPlayingOnLabel(color: colorScheme.primary),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
