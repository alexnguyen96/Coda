part of 'home_tab.dart';

/// The first shelves of the Home that each linked music service makes for the
/// person. Their titles open the rest of it.
class _HomeServicesSection extends ConsumerWidget {
  const _HomeServicesSection({required this.inset});

  final double inset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shelves =
        ref.watch(homeServiceShelvesProvider.select((s) => s.value)) ??
        const <HomeServiceShelf>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, (:service, :shelf)) in shelves.indexed) ...[
          if (index > 0) SizedBox(height: _homeServiceGap(context)),
          _HomeSection(
            title: _serviceShelfTitle(context, shelf),
            inset: inset,
            shelf: true,
            trailing: Text(service.label),
            onShowAll: () => pushPage<void>(
              context,
              (_) => ServiceFeedPage(service: service),
            ),
            child: _HomeServiceShelf(shelf: shelf, inset: inset + 8),
          ),
        ],
      ],
    );
  }
}

/// Between two shelves of a service, as between the sections of a page.
double _homeServiceGap(BuildContext context) => _homeMaterialPhone(context)
    ? _homePhoneSectionGap - _homePhoneHeadingSlack(context)
    : 28;

/// What stands over [shelf]: the service's own words, the day, or what is in
/// it.
String _serviceShelfTitle(BuildContext context, ServiceShelf shelf) {
  final l10n = context.l10n;
  if (shelf.title.isNotEmpty) return shelf.title;
  if (shelf.day case final day?) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(day, now)) return l10n.dateToday;
    if (DateUtils.isSameDay(day, DateUtils.addDaysToDate(now, -1))) {
      return l10n.dateYesterday;
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    return DateFormat.MMMMEEEEd(locale).format(day);
  }
  return switch (shelf.tiles.first.kind) {
    ServiceTileKind.song => l10n.searchSongs,
    ServiceTileKind.album => l10n.searchAlbums,
    ServiceTileKind.playlist => l10n.searchPlaylists,
    ServiceTileKind.artist => l10n.searchArtists,
  };
}

/// The songs of [shelf], and where each of its tiles stands among them.
(List<Track>, List<int>) _shelfSongs(ServiceShelf shelf) {
  final songs = <Track>[], places = <int>[];
  for (final tile in shelf.tiles) {
    places.add(songs.length);
    if (tile.song case final song?) songs.add(song);
  }
  return (songs, places);
}

class _HomeServiceShelf extends StatelessWidget {
  const _HomeServiceShelf({
    required this.shelf,
    required this.inset,
    this.wrap = false,
  });

  final ServiceShelf shelf;
  final double inset;

  /// See [_HomeShelf.wrap].
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final tiles = shelf.tiles;
    final (songs, places) = _shelfSongs(shelf);
    return _HomeShelfSize(
      inset: inset,
      builder: (context, coverSize) => _HomeShelf(
        inset: inset,
        coverSize: coverSize,
        wrap: wrap,
        captionLines: tiles.every((tile) => tile.about.isEmpty) ? 1 : 2,
        itemCount: tiles.length,
        itemBuilder: (context, index) => _HomeServiceTile(
          tile: tiles[index],
          size: coverSize,
          songs: songs,
          place: places[index],
        ),
      ),
    );
  }
}

/// A song plays or is downloaded, as one found online is; anything else opens
/// its page.
class _HomeServiceTile extends ConsumerWidget {
  const _HomeServiceTile({
    required this.tile,
    required this.size,
    required this.songs,
    required this.place,
  });

  final ServiceTile tile;
  final double size;

  /// The songs of the shelf, among which this one stands at [place].
  final List<Track> songs;
  final int place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final song = tile.song;
    void showOptions({Offset? position, bool held = false}) =>
        TrackCollectionQuickActions.showTrackOptionsSheet(
          context,
          ref,
          song!,
          position: position,
          held: held,
        );
    return _HomeShelfTile(
      size: size,
      round: tile.kind == ServiceTileKind.artist,
      title: tile.name,
      subtitle: tile.about,
      explicit: song?.explicit ?? false,
      semanticLabel: switch (tile.kind) {
        ServiceTileKind.song => l10n.a11yOpenTrackByArtist(
          tile.name,
          tile.about,
        ),
        ServiceTileKind.album => l10n.a11yOpenAlbum(tile.name),
        ServiceTileKind.playlist => l10n.a11yOpenItem(
          l10n.recentTypePlaylist,
          tile.name,
        ),
        ServiceTileKind.artist => tile.name,
      },
      cover: PlayerArtwork(
        artUri: tile.cover,
        colorScheme: Theme.of(context).colorScheme,
        cacheWidth: _homeCacheWidth(context, size),
        iconSize: 32,
      ),
      coverAction: song == null
          ? null
          : OnlineSongButton(
              track: song,
              queue: songs,
              queueIndex: place,
              size: 28,
              overArtwork: true,
            ),
      onLongPress: song == null ? null : () => showOptions(held: true),
      onTap: () => unawaited(
        song == null
            ? _openServiceTile(context, ref, tile)
            : openFoundSong(
                context,
                ref,
                song,
                queue: songs,
                queueIndex: place,
              ),
      ),
    );
  }
}

/// Opens the page of an album, a playlist or an artist of a service.
Future<void> _openServiceTile(
  BuildContext context,
  WidgetRef ref,
  ServiceTile tile,
) {
  if (tile.kind == ServiceTileKind.artist) {
    return navigateToArtist(
      context,
      artistName: tile.name,
      coverUrl: tile.cover,
    );
  }
  if (tile.kind == ServiceTileKind.album) {
    return pushPage<void>(
      context,
      (_) => AlbumScreen(
        albumId: tile.id,
        albumName: tile.name,
        coverUrl: tile.cover,
        artistName: tile.about.isEmpty ? null : tile.about,
      ),
    );
  }
  // One of the library is there already, with what the person did to it.
  final service = LibraryService.of(tile.id);
  final kept = service?.localPlaylistId(
    tile.id.replaceFirst('${service.scheme}:playlist:', ''),
  );
  if (kept != null &&
      ref.read(libraryCollectionsProvider).playlistById(kept) != null) {
    return pushPage<void>(
      context,
      (_) => LibraryTracksFolderScreen(
        mode: LibraryTracksFolderMode.playlist,
        playlistId: kept,
      ),
    );
  }
  return pushPage<void>(
    context,
    (_) => PlaylistScreen(
      playlistName: tile.name,
      coverUrl: tile.cover,
      tracks: const [],
      playlistId: tile.id,
    ),
  );
}

/// All that a linked service shows the person besides their library: its
/// Home, what they played, what is new, and what they play the most.
class ServiceFeedPage extends ConsumerStatefulWidget {
  const ServiceFeedPage({super.key, required this.service});

  final LibraryService service;

  @override
  ConsumerState<ServiceFeedPage> createState() => _ServiceFeedPageState();
}

class _ServiceFeedPageState extends ConsumerState<ServiceFeedPage> {
  ServicePage _page = ServicePage.home;

  /// What the page is narrowed to; '' for nothing.
  String _topic = '';

  ServiceFeedKey _key(String topic) =>
      (service: widget.service, page: _page, topic: topic);

  String _pageName(ServicePage page) {
    final l10n = context.l10n;
    return switch (page) {
      ServicePage.home => l10n.navHome,
      ServicePage.recent => l10n.serviceFeedRecent,
      ServicePage.releases => l10n.serviceFeedReleases,
      ServicePage.most => l10n.serviceFeedMost,
    };
  }

  /// The service names all but the spans of time.
  String _topicName(int index, ServiceTopic topic) {
    if (topic.name.isNotEmpty) return topic.name;
    final l10n = context.l10n;
    return switch (index) {
      0 => l10n.serviceFeedMonth,
      1 => l10n.serviceFeedHalfYear,
      _ => l10n.profileAllTime,
    };
  }

  Widget _topics(List<ServiceTopic> topics, double inset) {
    // A span of time is always chosen, the first to begin with.
    final spans = topics.every((topic) => topic.name.isEmpty);
    final chosen = _topic.isEmpty && spans ? topics.first.id : _topic;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
      child: AppChoiceChipGroup(
        child: Row(
          children: [
            for (final (id, name) in [
              if (!spans) ('', context.l10n.historyFilterAll),
              for (final (index, topic) in topics.indexed)
                (topic.id, _topicName(index, topic)),
            ])
              LibraryPill(
                key: ValueKey('service-topic-$id'),
                label: name,
                selection: id == chosen ? 1 : 0,
                selected: id == chosen,
                onTap: () => setState(() => _topic = id),
              ),
          ],
        ),
      ),
    );
  }

  Widget _shelf(ServiceShelf shelf, double inset) {
    // What was played last or the most is a list to read down.
    final list = shelf.isSongs && _page != ServicePage.home;
    final songs = list ? _shelfSongs(shelf).$1 : const <Track>[];
    return _HomeSection(
      title: _serviceShelfTitle(context, shelf),
      inset: inset,
      shelf: true,
      child: list
          ? SettingsGroup(
              children: [
                for (final (index, song) in songs.indexed)
                  OnlineSongRow(
                    song: song,
                    queue: songs,
                    queueIndex: index,
                    showDivider: index < songs.length - 1,
                    onTap: () => unawaited(
                      openFoundSong(
                        context,
                        ref,
                        song,
                        queue: songs,
                        queueIndex: index,
                      ),
                    ),
                  ),
              ],
            )
          : _HomeServiceShelf(
              shelf: shelf,
              inset: inset + 8,
              wrap: _page != ServicePage.home,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final service = widget.service;
    final pages = servicePagesOf(service);
    final inset =
        (context.isMornye ? mornyePageMargin() - 8 : 16) +
        homeContentInset(context);
    // The whole page knows what it can be narrowed to.
    final topics =
        ref.watch(
          serviceFeedProvider(_key('')).select((s) => s.value?.feed.topics),
        ) ??
        const <ServiceTopic>[];
    final provider = serviceFeedProvider(_key(_topic));
    final read = ref.watch(provider);
    final state = read.value;
    final shelves = state?.feed.shelves ?? const <ServiceShelf>[];
    final problem = switch (read.error) {
      ServiceException(:final problem) => problem,
      null => state?.problem,
      _ => ServiceProblem.unexpected,
    };
    return Scaffold(
      body: AppRefreshIndicator(
        onRefresh: () => ref.read(provider.notifier).refresh(),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (scroll) {
            // The shelves scroll too, sideways.
            if (scroll.metrics.axis == Axis.vertical &&
                scroll.metrics.extentAfter < 600 &&
                problem == null) {
              unawaited(ref.read(provider.notifier).more());
            }
            return false;
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              AppSliverHeader.page(
                title: service.label,
                actions: [
                  if (service == LibraryService.spotify)
                    AppIconButton(
                      tooltip: l10n.blendTitle,
                      icon: const Icon(Icons.group_add_outlined),
                      onPressed: () => unawaited(showSpotifyBlend(context)),
                    ),
                ],
              ),
              AppRefreshIndicator.sliver(),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 8, inset, 12),
                  child: LibraryViewToggle(
                    labels: [for (final page in pages) _pageName(page)],
                    selected: pages.indexOf(_page),
                    onChanged: (index) => setState(() {
                      _page = pages[index];
                      _topic = '';
                    }),
                  ),
                ),
              ),
              if (topics.isNotEmpty)
                SliverToBoxAdapter(child: _topics(topics, inset)),
              if (problem != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 8, inset, 16),
                    child: ErrorCard(
                      error: serviceProblemText(l10n, service, problem),
                      colorScheme: Theme.of(context).colorScheme,
                      onRetry: () => ref.read(provider.notifier).refresh(),
                      inline: shelves.isNotEmpty,
                    ),
                  ),
                )
              else if (shelves.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(
                      child: read.isLoading
                          ? const AppLoadingIndicator()
                          : Text(l10n.serviceFeedEmpty),
                    ),
                  ),
                ),
              SliverList.separated(
                itemCount: shelves.length,
                separatorBuilder: (context, _) =>
                    SizedBox(height: _homeServiceGap(context)),
                itemBuilder: (context, index) => _shelf(shelves[index], inset),
              ),
              if (state?.more ?? false)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: AppLoadingIndicator()),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
              const NavBarSliverSpacer(),
            ],
          ),
        ),
      ),
    );
  }
}
