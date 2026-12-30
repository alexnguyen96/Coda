import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/explore_provider.dart';
import 'package:mornye/providers/song_tap_provider.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/utils/cover_shape.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_feed.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/error_card.dart';
import 'package:mornye/widgets/home_feed/feed_host.dart';
import 'package:mornye/widgets/home_feed/feed_tone.dart' show feedCoverOf;

/// A page behind the feed: the whole of a section, or the sections of a mood.
class CodaFeedPage extends ConsumerStatefulWidget {
  const CodaFeedPage({
    super.key,
    required this.title,
    required this.host,
    this.section,
    this.page,
  }) : assert(section != null || page != null);

  final String title;
  final FeedHost host;

  /// Its entries show at once, until the whole list is there.
  final ExploreSection? section;

  /// Where the extension keeps the rest. Without it [section] is all.
  final ExploreSectionPage? page;

  @override
  ConsumerState<CodaFeedPage> createState() => _CodaFeedPageState();
}

class _CodaFeedPageState extends ConsumerState<CodaFeedPage> {
  /// The types a list of several can be narrowed to, in the order of Search.
  static const _types = ['track', 'album', 'playlist', 'artist'];

  List<ExploreSection>? _read;
  CodaFeedBlock? _all;

  /// The type in sight; null for all.
  String? _type;
  CodaFeedBlock? _chosen;

  /// The songs are looked up by their list, so it changes only with the
  /// answer or the chosen type.
  CodaFeedBlock _blockOf(List<ExploreSection>? read) {
    if (_all == null || !identical(read, _read)) {
      final own = widget.section!;
      final all = read == null || read.isEmpty ? own : read.first;
      _read = read;
      _chosen = null;
      _all = CodaFeedBlock(all.items.length > own.items.length ? all : own);
    }
    final all = _all!;
    final type = _type;
    if (type == null) return all;
    return _chosen ??= CodaFeedBlock(
      ExploreSection(
        uri: all.section.uri,
        title: all.section.title,
        items: [
          for (final item in all.items)
            if (item.type == type) item,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final answer = page == null
        ? null
        : ref.watch(exploreSectionPageProvider(page));
    final read = answer?.value;
    final loading = answer?.isLoading ?? false;
    final failed = !loading && (answer?.hasError ?? false);
    // A service may answer with a page of sections instead of a list.
    final asSections =
        widget.section == null || (read != null && read.length > 1);
    final block = asSections ? null : _blockOf(read);
    final songs = block != null && block.items.every((i) => i.type == 'track')
        ? block.items
        : null;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(
            title: widget.title,
            actions: [
              if (songs != null && songs.length > 1 && !loading)
                if (ref.watch(songTapStreamsProvider))
                  AppIconButton(
                    tooltip: context.l10n.tooltipPlay,
                    icon: const AppIcon(CupertinoIcons.play_circle),
                    onPressed: () => widget.host.playAll(context, ref, songs),
                  )
                else
                  AppIconButton(
                    tooltip: context.l10n.downloadAllCount(songs.length),
                    icon: const AppIcon(CupertinoIcons.cloud_download),
                    onPressed: () => widget.host.takeAll(
                      context,
                      ref,
                      songs,
                      title: widget.title,
                    ),
                  ),
            ],
          ),
          if (block != null) ..._list(context, block),
          if (asSections && read != null)
            CodaFeedSliver(sections: read, host: widget.host),
          if (loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: AppLoadingIndicator()),
              ),
            ),
          if (failed)
            SliverPadding(
              padding: const EdgeInsets.all(CodaTheme.pageInset),
              sliver: SliverToBoxAdapter(
                child: ErrorCard(
                  inline: true,
                  error: context.l10n.searchFeedLoadFailed,
                  colorScheme: Theme.of(context).colorScheme,
                  onRetry: () =>
                      ref.invalidate(exploreSectionPageProvider(page!)),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }

  List<Widget> _list(BuildContext context, CodaFeedBlock block) => [
    ?_filter(context),
    CodaFeedWhole(
      block: block,
      host: widget.host,
      ranked: widget.section!.isRanked && _type == null,
    ),
  ];

  /// iOS 9's segments, one for each type of a long list that has several.
  Widget? _filter(BuildContext context) {
    final items = _all?.items ?? const <ExploreItem>[];
    if (items.length < 8) return null;
    final present = [
      for (final type in _types)
        if (items.any((item) => item.type == type)) type,
    ];
    if (present.length < 2) return null;
    final l10n = context.l10n;
    final choices = [null, ...present];
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CodaTheme.pageInset,
          vertical: 2,
        ),
        child: CodaSegmentedControl(
          labels: [
            for (final type in choices)
              switch (type) {
                null => l10n.historyFilterAll,
                'album' => l10n.searchAlbums,
                'playlist' => l10n.searchPlaylists,
                'artist' => l10n.searchArtists,
                _ => l10n.searchSongs,
              },
          ],
          selectedIndex: choices.indexOf(_type),
          onChanged: (index) => setState(() {
            _type = choices[index];
            _chosen = null;
          }),
        ),
      ),
    );
  }
}

/// All of a section down the page: lines of songs, banners, or covers three
/// across.
class CodaFeedWhole extends StatelessWidget {
  const CodaFeedWhole({
    super.key,
    required this.block,
    required this.host,
    this.ranked = false,
  });

  final CodaFeedBlock block;
  final FeedHost host;
  final bool ranked;

  @override
  Widget build(BuildContext context) => CoverShapeBuilder(
    url: block.items.map(feedCoverOf).nonNulls.firstOrNull,
    builder: (context, ratio) => _build(context, block.formFor(ratio)),
  );

  Widget _build(BuildContext context, CodaFeedForm form) {
    final items = block.items;
    switch (form) {
      case CodaFeedForm.moods:
        return SliverToBoxAdapter(
          child: CodaMoodList(items: items, host: host),
        );
      case CodaFeedForm.banners:
        return SliverList.separated(
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(height: 1),
          itemBuilder: (context, index) =>
              CodaFeedBanner(item: items[index], among: items, host: host),
        );
      case CodaFeedForm.songs:
        return SliverPadding(
          padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
          sliver: SliverFixedExtentList.builder(
            itemExtent: CodaListRow.heightOf(context),
            itemCount: items.length,
            itemBuilder: (context, index) => CodaFeedSong(
              item: items[index],
              among: items,
              host: host,
              number: ranked ? index + 1 : null,
            ),
          ),
        );
      case CodaFeedForm.artists || CodaFeedForm.covers:
        return SliverLayoutBuilder(
          builder: (context, constraints) {
            final measure = CodaCoverMeasure.of(constraints.crossAxisExtent);
            return SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: measure.columns,
                crossAxisSpacing: codaCoverGap,
                mainAxisExtent: CodaCoverMeasure.extent(context, measure.side),
              ),
              itemCount: items.length,
              itemBuilder: (context, index) => CodaFeedCover(
                item: items[index],
                among: items,
                host: host,
                side: measure.side,
              ),
            );
          },
        );
    }
  }
}
