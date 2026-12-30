import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/explore_provider.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/cover_shape.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/coda/coda_span_card.dart';
import 'package:mornye/widgets/home_feed/feed_art.dart';
import 'package:mornye/widgets/home_feed/feed_host.dart';
import 'package:mornye/widgets/home_feed/feed_moods.dart' show feedMoodColor;
import 'package:mornye/widgets/home_feed/feed_plan.dart' show FeedBlock;
import 'package:mornye/widgets/home_feed/feed_snap.dart';
import 'package:mornye/widgets/home_feed/feed_tone.dart' show feedCoverOf;
import 'package:mornye/widgets/now_playing_indicator.dart';
import 'package:mornye/widgets/search_sleeves/sleeve_button.dart'
    show SleeveAction;
import 'package:mornye/widgets/song_length.dart';

/// The form a section of a feed takes in Coda.
enum CodaFeedForm { banners, songs, artists, covers, moods }

/// One section with the form its entries ask for. It keeps the list its songs
/// are looked up by, so it is made once for each answer of the feed.
class CodaFeedBlock {
  CodaFeedBlock(this.section) : items = FeedBlock.uniqueItems(section.items);

  final ExploreSection section;
  final List<ExploreItem> items;

  bool _all(String type) => items.every((item) => item.type == type);

  /// The picture that tells whether the section holds banners.
  String? get _sample => items.map(feedCoverOf).nonNulls.firstOrNull;

  CodaFeedForm formFor(double? ratio) {
    if (section.isMoods) return CodaFeedForm.moods;
    if (section.isFeatured ||
        items.every((item) => item.featuredCoverUrl?.isNotEmpty ?? false)) {
      return CodaFeedForm.banners;
    }
    final wide = CoverShape.isWide(ratio);
    // A list of songs stays one where their pictures come from videos.
    if (_all('track') && (!wide || section.isQuickPicks || section.isRanked)) {
      return CodaFeedForm.songs;
    }
    if (_all('artist')) return CodaFeedForm.artists;
    return wide ? CodaFeedForm.banners : CodaFeedForm.covers;
  }

  static List<CodaFeedBlock> of(List<ExploreSection> sections) => [
    for (final section in sections)
      if (section.items.isNotEmpty) CodaFeedBlock(section),
  ];
}

/// The feed of a home extension as iOS 9 set out its New page: banners from
/// side to side, covers three across, songs in columns, each under a band
/// with its name.
class CodaFeedSliver extends StatefulWidget {
  const CodaFeedSliver({super.key, required this.sections, required this.host});

  final List<ExploreSection> sections;
  final FeedHost host;

  @override
  State<CodaFeedSliver> createState() => _CodaFeedSliverState();
}

class _CodaFeedSliverState extends State<CodaFeedSliver> {
  late List<CodaFeedBlock> _blocks = CodaFeedBlock.of(widget.sections);

  @override
  void didUpdateWidget(CodaFeedSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.sections, widget.sections)) {
      _blocks = CodaFeedBlock.of(widget.sections);
    }
  }

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: _blocks.length,
    itemBuilder: (context, index) => CodaFeedSection(
      key: ValueKey(('coda-feed', _blocks[index].section.uri, index)),
      block: _blocks[index],
      host: widget.host,
      first: index == 0,
    ),
  );
}

/// One section under its band.
class CodaFeedSection extends StatelessWidget {
  const CodaFeedSection({
    super.key,
    required this.block,
    required this.host,
    this.first = false,
  });

  final CodaFeedBlock block;
  final FeedHost host;

  /// At the head of the page, where banners take turns in one place.
  final bool first;

  /// The banners and the tiles of a section on the page; the rest is a press
  /// on its band away.
  static const _mostBanners = 3;
  static const _mostMoods = 12;

  @override
  Widget build(BuildContext context) {
    final sample = block._sample;
    return CoverShapeBuilder(
      url: sample,
      builder: (context, ratio) => _build(context, block.formFor(ratio)),
    );
  }

  Widget _build(BuildContext context, CodaFeedForm form) {
    final section = block.section;
    final items = block.items;
    final turns = first && form == CodaFeedForm.banners && !context.isPaper;
    final shown = switch (form) {
      CodaFeedForm.banners =>
        turns ? items.length : math.min(items.length, _mostBanners),
      CodaFeedForm.moods => math.min(items.length, _mostMoods),
      _ => items.length,
    };
    final opens =
        section.more != null ||
        shown < items.length ||
        (form != CodaFeedForm.banners &&
            form != CodaFeedForm.moods &&
            items.length >= 6);
    final all = opens ? () => host.openAll(context, section) : null;
    final title = section.title.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          CodaSectionBand(title: title, onOpen: all)
        else if (all != null && shown < items.length)
          CodaSectionBand(title: context.l10n.searchShowAll, onOpen: all),
        switch (form) {
          CodaFeedForm.banners when turns => CodaSpanPager(
            itemCount: items.length,
            itemBuilder: (context, index) =>
                CodaFeedBanner(item: items[index], among: items, host: host),
          ),
          CodaFeedForm.banners => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in items.take(shown))
                Padding(
                  padding: const EdgeInsets.only(bottom: 1),
                  child: CodaFeedBanner(item: item, among: items, host: host),
                ),
            ],
          ),
          CodaFeedForm.songs => _SongColumns(block: block, host: host),
          CodaFeedForm.moods => CodaMoodList(
            items: items.take(shown).toList(),
            host: host,
          ),
          CodaFeedForm.artists || CodaFeedForm.covers => CodaCoverShelf(
            rows: form == CodaFeedForm.artists ? 1 : 2,
            captionLines: items.every((item) => item.artists.isEmpty) ? 1 : 2,
            itemCount: items.length,
            itemBuilder: (context, index, side) => CodaFeedCover(
              item: items[index],
              among: items,
              host: host,
              side: side,
            ),
          ),
        },
      ],
    );
  }
}

/// A banner of the feed.
class CodaFeedBanner extends StatelessWidget {
  const CodaFeedBanner({
    super.key,
    required this.item,
    required this.among,
    required this.host,
  });

  final ExploreItem item;

  /// The list [item] is looked up with, when it is a song.
  final List<ExploreItem> among;
  final FeedHost host;

  static String? pictureOf(ExploreItem item) {
    final wide = item.featuredCoverUrl;
    return wide != null && wide.isNotEmpty ? wide : item.coverUrl;
  }

  @override
  Widget build(BuildContext context) {
    final picture = pictureOf(item);
    final byline = item.artists.trim();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Builder(
          builder: (card) => CodaSpanCard(
            pictureUrl: picture,
            picture: FeedArt(
              item: item,
              url: picture,
              width: width,
              height: CodaSpanCard.heightFor(width),
            ),
            heading: item.heading?.trim() ?? '',
            title: item.name,
            description: item.description?.trim() ?? '',
            byline: byline,
            onTap: () => host.open(card, item, coverSide: width),
            onMenu: (at) => host.menu(card, item, position: at),
            action: item.type != 'track'
                ? null
                : Consumer(
                    builder: (context, ref, _) =>
                        _songButton(context, ref, host, item, among),
                  ),
          ),
        );
      },
    );
  }
}

/// A square or a person on a shelf or in a grid.
class CodaFeedCover extends StatelessWidget {
  const CodaFeedCover({
    super.key,
    required this.item,
    required this.among,
    required this.host,
    required this.side,
  });

  final ExploreItem item;

  /// The list [item] is looked up with, when it is a song.
  final List<ExploreItem> among;
  final FeedHost host;
  final double side;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (tile) => CodaCoverTile(
      side: side,
      cover: FeedArt(item: item, width: side),
      title: item.name,
      subtitle: item.artists,
      explicit: item.explicit ?? false,
      round: item.type == 'artist',
      onTap: () => host.open(tile, item, coverSide: side),
      onMenu: (at) => host.menu(tile, item, position: at),
      action: item.type != 'track'
          ? null
          : Consumer(
              builder: (context, ref, _) =>
                  _songButton(context, ref, host, item, among),
            ),
    ),
  );
}

Widget _songButton(
  BuildContext context,
  WidgetRef ref,
  FeedHost host,
  ExploreItem item,
  List<ExploreItem> among,
) {
  final (:action, :press) = host.watchSong(context, ref, item, among).main;
  return CodaRoundButton(
    icon: action.icon,
    label: '${feedActionLabel(context, action)}, ${item.name}',
    progress: action == SleeveAction.loading
        ? host.watchProgress(ref, item)
        : null,
    onPressed: press,
  );
}

/// Songs in columns of five that a finger pages through.
class _SongColumns extends StatelessWidget {
  const _SongColumns({required this.block, required this.host});

  final CodaFeedBlock block;
  final FeedHost host;

  static const _perColumn = 5;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final songs = block.items;
      final width = constraints.maxWidth;
      final shown = width >= 640 ? (width / 340).floor() : 1;
      final many = songs.length > _perColumn * shown;
      // The next column shows at the edge.
      final column = (width - CodaTheme.pageInset - (many ? 24 : 0)) / shown;
      final row = CodaListRow.heightOf(context);
      final rows = math.min(_perColumn, songs.length);
      return SizedBox(
        height: row * rows,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
          physics: FeedSnapPhysics(extent: column),
          itemExtent: column,
          itemCount: (songs.length / _perColumn).ceil(),
          itemBuilder: (context, index) {
            final from = index * _perColumn;
            final to = math.min(songs.length, from + _perColumn);
            return Column(
              children: [
                for (var i = from; i < to; i++)
                  CodaFeedSong(
                    item: songs[i],
                    among: songs,
                    host: host,
                    number: block.section.isRanked ? i + 1 : null,
                    last: i == to - 1,
                  ),
              ],
            );
          },
        ),
      );
    },
  );
}

/// The line of a song: a press on it plays it or brings it here, its button
/// does the other, and the dots open its menu.
class CodaFeedSong extends ConsumerWidget {
  const CodaFeedSong({
    super.key,
    required this.item,
    required this.among,
    required this.host,
    this.number,
    this.last = false,
  });

  final ExploreItem item;
  final List<ExploreItem> among;
  final FeedHost host;
  final int? number;
  final bool last;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final song = host.watchSong(context, ref, item, among);
    final button = song.button;
    final (:action, :press) = button ?? song.main;
    final loading = action == SleeveAction.loading;
    final label = feedActionLabel(context, action);
    return Builder(
      builder: (row) => CodaListRow(
        number: number,
        last: last,
        title: item.name,
        subtitle: [
          item.artists,
          if ((item.albumName ?? '').isNotEmpty) item.albumName!,
        ].where((part) => part.isNotEmpty).join(' \u2022 '),
        explicit: item.explicit ?? false,
        tinted: song.current,
        cover: Stack(
          fit: StackFit.expand,
          children: [
            FeedArt(item: item, width: 44),
            if (song.current)
              ColoredBox(
                color: const Color(0x73000000),
                child: Center(
                  child: NowPlayingIndicator(
                    playing: song.playing,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
          ],
        ),
        onTap: song.tap ?? () => host.open(row, item),
        onMenu: (at) => host.menu(row, item, position: at),
        trailing: [
          if (loading)
            CodaRoundButton(
              icon: CupertinoIcons.stop_fill,
              label: '$label, ${item.name}',
              progress: host.watchProgress(ref, item),
              onPressed: press,
            )
          else if (button != null &&
              (!song.owned || action == SleeveAction.retry))
            AppIconButton(
              tooltip: '$label, ${item.name}',
              color: scheme.primary,
              iconSize: 21,
              icon: AppIcon(switch (action) {
                SleeveAction.get => CupertinoIcons.cloud_download,
                SleeveAction.waiting => CupertinoIcons.clock,
                SleeveAction.retry => CupertinoIcons.arrow_clockwise,
                SleeveAction.play => CupertinoIcons.play_circle,
                SleeveAction.pause => CupertinoIcons.pause_circle,
                final action => action.icon,
              }),
              onPressed: press,
            ),
          SongLength.seconds(item.durationMs ~/ 1000),
          Builder(
            builder: (button) => AppIconButton(
              tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
              color: scheme.primary,
              iconSize: 19,
              icon: const AppIcon(CupertinoIcons.ellipsis),
              onPressed: () => host.menu(button, item),
            ),
          ),
        ],
      ),
    );
  }
}

/// Moods and genres as lines of a list, two across, each with the color its
/// service gives it.
class CodaMoodList extends StatelessWidget {
  const CodaMoodList({super.key, required this.items, required this.host});

  final List<ExploreItem> items;
  final FeedHost host;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = math.max(2, (constraints.maxWidth / 220).floor());
      final width = constraints.maxWidth / columns;
      return Wrap(
        children: [
          for (final (index, item) in items.indexed)
            SizedBox(
              width: width,
              child: _MoodLine(
                item: item,
                color: feedMoodColor(item, index),
                host: host,
                divided: index % columns != columns - 1,
              ),
            ),
        ],
      );
    },
  );
}

class _MoodLine extends StatelessWidget {
  const _MoodLine({
    required this.item,
    required this.color,
    required this.host,
    required this.divided,
  });

  final ExploreItem item;
  final Color color;
  final FeedHost host;

  /// Another stands after it on the line.
  final bool divided;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final line = BorderSide(
      color: scheme.outlineVariant,
      width: CodaTheme.lineWidth(context),
    );
    return Builder(
      builder: (tile) => CodaPress(
        label: item.name,
        onTap: () => host.openMood(tile, item, color: color),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: BorderDirectional(
              bottom: line,
              end: divided ? line : BorderSide.none,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                CodaTheme.pageInset,
                8,
                10,
                8,
              ),
              child: Row(
                children: [
                  if (!context.isPaper)
                    Container(
                      width: 4,
                      height: 22,
                      margin: const EdgeInsetsDirectional.only(end: 10),
                      color: color,
                    ),
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        height: 1.2,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  Icon(
                    CupertinoIcons.chevron_forward,
                    size: 14,
                    color: scheme.outline.withValues(alpha: 0.7),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
