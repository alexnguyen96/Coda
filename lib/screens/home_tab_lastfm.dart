part of 'home_tab.dart';

/// A shelf Last.fm fills: its title opens the whole of it, and the band says
/// where it is from.
class _HomeLastfmSection extends ConsumerWidget {
  const _HomeLastfmSection({required this.section, required this.inset});

  final HomeSection section;
  final double inset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shelf = section.lastfm!;
    final picks =
        ref.watch(lastfmShelfProvider(shelf).select((s) => s.value)) ??
        const <LastfmPick>[];
    final title = homeSectionName(context.l10n, section);
    return _HomeSection(
      title: title,
      inset: inset,
      shelf: true,
      trailing: Text(homeSourceName(context.l10n, section)),
      onShowAll: () =>
          pushPage<void>(context, (_) => _HomeLastfmPage(section: section)),
      child: _HomeLastfmShelf(picks: picks, inset: inset + 8),
    );
  }
}

/// Everything on one Last.fm shelf, line under line.
class _HomeLastfmPage extends ConsumerWidget {
  const _HomeLastfmPage({required this.section});

  final HomeSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picks =
        ref.watch(
          lastfmShelfProvider(section.lastfm!).select((s) => s.value),
        ) ??
        const <LastfmPick>[];
    return _HomeShelfPage(
      title: homeSectionName(context.l10n, section),
      sections: [
        _HomeLastfmShelf(
          picks: picks,
          inset: mornyePageMargin() + homeContentInset(context),
          wrap: true,
        ),
      ],
    );
  }
}

class _HomeLastfmShelf extends StatelessWidget {
  const _HomeLastfmShelf({
    required this.picks,
    required this.inset,
    this.wrap = false,
  });

  final List<LastfmPick> picks;
  final double inset;

  /// See [_HomeShelf.wrap].
  final bool wrap;

  @override
  Widget build(BuildContext context) => _HomeShelfSize(
    inset: inset,
    builder: (context, coverSize) => _HomeShelf(
      inset: inset,
      coverSize: coverSize,
      wrap: wrap,
      captionLines: picks.every((pick) => pick.kind == LastfmPickKind.artist)
          ? 1
          : 2,
      itemCount: picks.length,
      itemBuilder: (context, index) =>
          _HomeLastfmTile(pick: picks[index], size: coverSize),
    ),
  );
}

/// An artist or an album opens its page. A song plays from the Library when
/// it is there, and else is downloaded as a recommended one is.
class _HomeLastfmTile extends ConsumerWidget {
  const _HomeLastfmTile({required this.pick, required this.size});

  final LastfmPick pick;
  final double size;

  String _subtitle(BuildContext context) {
    final date = pick.date;
    if (date != null && date.isAfter(DateTime.now())) {
      final locale = Localizations.localeOf(context).toLanguageTag();
      return context.l10n.homeLastfmReleaseOut(
        DateFormat.MMMd(locale).format(date),
      );
    }
    if (pick.yearsAgo > 0) {
      return '${DateTime.now().year - pick.yearsAgo} · ${pick.artist}';
    }
    return pick.artist;
  }

  Future<void> _openSong(BuildContext context, WidgetRef ref) async {
    final library = ref.read(recognitionLibraryProvider);
    RecognitionLibraryMatch? match;
    try {
      match = await findRecognizedSong(
        RecognizedSong(
          title: pick.name,
          artist: pick.artist,
          isrc: pick.isrc,
          recognizedAt: DateTime.now(),
        ),
        library,
      );
    } on Object {
      // A Library that cannot be read right now has no song to play.
    }
    if (!context.mounted) return;
    if (match != null) {
      try {
        await ref
            .read(playbackProvider.notifier)
            .playLocalPath(
              path: match.path,
              title: match.title,
              artist: match.artist,
              album: match.album,
              coverUrl: match.coverUrl.isNotEmpty
                  ? match.coverUrl
                  : pick.image ?? '',
            );
      } on Object catch (error) {
        if (context.mounted) showCannotOpenFileSnackBar(context, error);
      }
      return;
    }
    // Without its number in the catalog a download could take another song
    // of that name: Search shows what there is.
    if (pick.catalogId == null) {
      ShellNavigationService.requestSearch(
        query: '${pick.artist} ${pick.name}',
      );
      return;
    }
    await downloadSingleTrack(context, ref, pick.toTrack());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final artist = pick.kind == LastfmPickKind.artist;
    final song = pick.kind == LastfmPickKind.song;
    final cacheWidth = _homeCacheWidth(context, size);
    final track = song ? pick.toTrack() : null;
    void showOptions({Offset? position, bool held = false}) =>
        TrackCollectionQuickActions.showTrackOptionsSheet(
          context,
          ref,
          track!,
          position: position,
          held: held,
        );
    final tile = _HomeShelfTile(
      size: size,
      round: artist,
      title: pick.name,
      subtitle: artist ? '' : _subtitle(context),
      explicit: pick.explicit,
      semanticLabel: switch (pick.kind) {
        LastfmPickKind.artist => pick.name,
        LastfmPickKind.album => l10n.a11yOpenAlbum(pick.name),
        LastfmPickKind.song => l10n.a11yOpenTrackByArtist(
          pick.name,
          pick.artist,
        ),
      },
      cover: PlayerArtwork(
        artUri: pick.image,
        colorScheme: Theme.of(context).colorScheme,
        cacheWidth: cacheWidth,
        iconSize: 32,
      ),
      coverAction: track == null || !track.hasPreview
          ? null
          : PreviewButton(
              track: track,
              size: 28,
              dense: isDesktopPlatform,
              overArtwork: true,
            ),
      onLongPress: song ? () => showOptions(held: true) : null,
      onTap: () => switch (pick.kind) {
        LastfmPickKind.artist => navigateToArtist(
          context,
          artistName: pick.name,
          coverUrl: pick.image,
        ),
        LastfmPickKind.album => navigateToAlbum(
          context,
          albumName: pick.name,
          artistName: pick.artist,
          coverUrl: pick.image,
          previewCacheWidth: cacheWidth,
        ),
        LastfmPickKind.song => _openSong(context, ref),
      },
    );
    return song
        ? DesktopContextMenuRegion(
            onContextMenu: (position) => showOptions(position: position),
            child: tile,
          )
        : tile;
  }
}

/// Leads to connecting Last.fm while nothing is connected, from the end of
/// Home, where its shelves would be.
class _HomeLastfmInvite extends ConsumerWidget {
  const _HomeLastfmInvite();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wanted = ref.watch(
      settingsProvider.select(
        (s) => HomeSection.values.any(
          (section) => section.lastfm != null && s.homeShows(section),
        ),
      ),
    );
    if (!wanted || ref.watch(lastfmListenerProvider) != null) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: SettingsGroup(
        children: [
          SettingsItem(
            key: const ValueKey('home-lastfm-invite'),
            leading: const AccountLogoTile(AccountLogo.lastfm),
            title: l10n.homeLastfmConnectTitle,
            subtitle: l10n.homeLastfmConnectMessage,
            onTap: () => pushPage<void>(context, (_) => const AccountsPage()),
            showDivider: false,
          ),
        ],
      ),
    );
  }
}

/// Continue listening as a line of an iOS 9 list: the cover, the names over
/// how far it was heard, and a bare play mark.
class _HomeCodaResume extends StatelessWidget {
  const _HomeCodaResume({
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.progress,
    required this.playing,
    required this.loading,
    required this.onOpen,
    required this.onToggle,
  });

  static const coverSize = 80.0;

  final Widget cover;
  final String title;
  final String subtitle;
  final Widget progress;
  final bool playing;
  final bool loading;
  final VoidCallback onOpen;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    // A card of its own, with the cover filling its first end.
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: Corners.circular(Corners.card),
        border: paper
            ? Border.all(color: CodaTheme.barLine(context), width: 1.5)
            : null,
      ),
      child: ClipRRect(
        borderRadius: Corners.circular(Corners.card),
        child: ColoredBox(
          color: paper ? scheme.surface : scheme.surfaceContainer,
          child: Row(
            children: [
              Expanded(
                child: CodaPress(
                  onTap: loading ? null : onOpen,
                  label: '$title, $subtitle',
                  child: Row(
                    children: [
                      SizedBox.square(dimension: coverSize, child: cover),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(
                                context,
                              ).textTheme.bodyLarge?.copyWith(fontSize: 16),
                            ),
                            if (subtitle.isNotEmpty)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: CodaTheme.caption(context),
                              ),
                            const SizedBox(height: 10),
                            progress,
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox.square(
                dimension: 60,
                child: loading
                    ? Center(
                        child: AppLoadingIndicator(
                          size: 22,
                          color: scheme.primary,
                        ),
                      )
                    : IconButton(
                        tooltip: playing ? l10n.actionPause : l10n.tooltipPlay,
                        color: scheme.primary,
                        icon: AppIcon(
                          playing
                              ? CupertinoIcons.pause_fill
                              : CupertinoIcons.play_fill,
                          size: 26,
                        ),
                        onPressed: onToggle,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
