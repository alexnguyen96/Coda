import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/coda_tint.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/cover_shape.dart';
import 'package:mornye/widgets/album_detail_header.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_cover_ground.dart';
import 'package:mornye/widgets/coda/coda_picture_header.dart';
import 'package:mornye/widgets/collection_hero/collection_hero.dart'
    show HeroPictureKind;
import 'package:mornye/widgets/collection_hero/hero_scope.dart'
    show DetailsAtStart;
import 'package:mornye/widgets/header_toolbar_actions.dart';
import 'package:mornye/widgets/marked_name.dart';
import 'package:mornye/widgets/motion_header_banner.dart';
import 'package:mornye/widgets/sliver_layout_info_builder.dart';

part 'coda_moving_header.dart';

/// The side of the cover beside an album's name.
double codaHeaderCoverSize(double width) => (width * 0.31).clamp(104.0, 168.0);

/// The top of an album, a playlist or a song's page as iOS 9 had it, over the
/// blurred cover: a small cover with Play on it, the name, the artist and the
/// page's buttons beside it, and Shuffle in a row under both. A picture that
/// is wider than tall takes the whole width over the name instead, with the
/// buttons on it. One that moves takes the whole top of the page, under the
/// bar too (see [_MovingTop]).
List<Widget> codaCollectionHeader(
  BuildContext context,
  AlbumDetailHeader header,
) {
  if (header.hero == HeroPictureKind.portrait) {
    final details = [?header.subtitle, ?header.meta];
    return CodaPictureHeader(
      title: header.title,
      identity: CodaPictureName(header.title),
      picture: header.background,
      details: details.isEmpty ? null : _Details(children: details),
      actions: header.actions,
      leading: header.leading,
      barTitle: header.appBarTitle,
      barActions: header.appBarActions ?? const [],
    ).slivers(context);
  }
  final picture = header.bannerSource ?? header.paletteSource;
  final video = switch (header.background) {
    MotionHeaderBanner(:final videoUrl) => videoUrl,
    _ => null,
  };
  double? wide(double? ratio) =>
      video == null && CoverShape.isWide(ratio) ? ratio : null;

  // While songs are picked or moved, the bar has what that takes.
  final picks = header.appBarTitle != null;
  final barActions = header.appBarActions ?? const <Widget>[];
  final roomy =
      !picks &&
      header.actions != null &&
      barActions.isNotEmpty &&
      MediaQuery.sizeOf(context).width >= _roomForAll;
  Widget bar(double? ratio, {_MovingPlace? moving}) => CodaRevealBar(
    title: header.appBarTitle ?? header.title,
    always: picks || header.showTitleInAppBar,
    clear: moving != null || CodaTint.of(context) != null,
    clearUntil: moving == null ? null : (_, _) => moving.name - 10,
    actionsBelow: roomy && wide(ratio) == null,
    revealAt: (width, viewport) => moving != null
        ? moving.name + 26
        : switch (wide(ratio)) {
            final ratio? => _spanHeight(width, viewport, ratio) + 36,
            null => 40,
          },
    leading: header.leading,
    actions: barActions,
  );
  Widget top(double? ratio) => _CollectionTop(
    header: header,
    ratio: wide(ratio),
    more: roomy && wide(ratio) == null ? barActions : const [],
  );
  return [
    _MovingBuilder(
      video: video,
      builder: (context, moving, _) => moving != null
          ? bar(null, moving: moving)
          : CoverShapeBuilder(
              url: picture,
              builder: (context, ratio) => bar(ratio),
            ),
    ),
    _MovingBuilder(
      video: video,
      builder: (context, moving, late) => moving != null
          ? _MovingTop(
              place: moving,
              late: late,
              video: video!,
              header: header,
              more: roomy ? barActions : const [],
            )
          : SliverToBoxAdapter(
              child: CoverShapeBuilder(
                url: picture,
                builder: (context, ratio) => top(ratio),
              ),
            ),
    ),
  ];
}

/// From this width the bar's buttons fit beside the page's own.
const _roomForAll = 350.0;

/// How many buttons [widget] draws, as near as it can be told from outside.
int _buttonsIn(Widget widget) => switch (widget) {
  HeaderCircleButton() || HeaderMoreButton() => 1,
  HeaderToolbarGroup(:final children) => children.fold(
    0,
    (count, child) => count + _buttonsIn(child),
  ),
  // Share and More.
  _ => 2,
};

double _spanHeight(double width, double viewport, double ratio) =>
    math.min(width / ratio.clamp(1.2, 3), math.max(160, viewport * 0.5));

/// A name in white on a picture.
class CodaPictureName extends StatelessWidget {
  const CodaPictureName(this.name, {super.key});

  final String name;

  @override
  Widget build(BuildContext context) =>
      Semantics(header: true, child: Text(name, style: styleOf(context)));

  static TextStyle styleOf(BuildContext context) => TextStyle(
    fontSize: 28,
    height: 1.15,
    letterSpacing: -0.4,
    fontWeight: context.isPaper ? FontWeight.w700 : FontWeight.w300,
    color: Colors.white,
    shadows: context.isPaper
        ? null
        : const [Shadow(color: Color(0x59000000), blurRadius: 8)],
  );
}

/// What both forms of the header set out: the page's buttons at their places
/// and the lines about it.
abstract class _CollectionParts extends StatelessWidget {
  const _CollectionParts({required this.header, this.more = const []});

  final AlbumDetailHeader header;

  /// The bar's buttons, where they stand beside the cover.
  final List<Widget> more;

  Widget _placed(
    BuildContext context,
    CodaPlace place, {
    bool whole = false,
    Color? color,
  }) => CodaSliverNavBar.bare(
    context,
    CodaPlaced(
      place: place,
      whole: whole,
      more: place == CodaPlace.icons ? more : const [],
      moreCount: place == CodaPlace.icons
          ? more.fold(0, (count, action) => count + _buttonsIn(action))
          : 0,
      child: header.actions!,
    ),
    color: color,
  );

  /// Shuffle, or the hairline over the songs where nothing shuffles.
  Widget _line(BuildContext context) => header.actions == null
      ? Padding(
          padding: const EdgeInsets.symmetric(horizontal: CodaTheme.pageInset),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: codaHairline(context)),
            ),
          ),
        )
      : _placed(context, CodaPlace.line);

  Widget _details(BuildContext context, {double size = 20}) => _Details(
    children: [
      header.titlePlaceholder ??
          Semantics(
            header: true,
            child: Text.rich(
              TextSpan(
                text: header.title,
                children: [
                  if (header.explicit) explicitMark(context, size: 15),
                ],
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: header.title.length > 40 ? size * 0.9 : size,
                height: 1.14,
                letterSpacing: -0.2,
                fontWeight: context.isPaper ? FontWeight.w600 : FontWeight.w300,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
      ?header.subtitle,
      ?header.meta,
    ],
  );
}

class _CollectionTop extends _CollectionParts {
  const _CollectionTop({
    required super.header,
    required this.ratio,
    super.more,
  });

  /// The shape of a picture that takes the whole width; null leaves the
  /// cover beside the name.
  final double? ratio;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final ratio = this.ratio;
      if (ratio != null) return _spanning(context, width, ratio);
      final under = MediaQuery.paddingOf(context).top + CodaTheme.navBarHeight;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          // From above the bar, with some to spare for a page pulled down.
          Positioned(
            left: 0,
            right: 0,
            top: -under - 160,
            bottom: 0,
            child: CodaCoverMist(source: header.paletteSource),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _beside(context, codaHeaderCoverSize(width)),
              const SizedBox(height: 11),
              _line(context),
            ],
          ),
        ],
      );
    },
  );

  Widget _spanning(BuildContext context, double width, double ratio) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: _spanHeight(width, MediaQuery.sizeOf(context).height, ratio),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRect(child: header.background),
            if (header.actions != null) ...[
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.55, 1],
                      colors: [Color(0x00000000), Color(0xa8000000)],
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                start: CodaTheme.pageInset,
                end: 6,
                bottom: 4,
                child: Row(
                  children: [
                    _placed(context, CodaPlace.cover),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: _placed(
                          context,
                          CodaPlace.icons,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          CodaTheme.pageInset,
          10,
          CodaTheme.pageInset,
          12,
        ),
        child: _details(context),
      ),
      _line(context),
    ],
  );

  Widget _cover(BuildContext context, double side) =>
      header.coverBuilder?.call(context, side) ??
      switch (header.background) {
        MotionHeaderBanner(:final fallback) => fallback,
        final picture => picture,
      };

  Widget _beside(BuildContext context, double side) {
    final tinted = CodaTint.of(context) != null;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        CodaTheme.pageInset,
        8,
        6,
        0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: side,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: tinted
                        ? Border.all(color: Colors.white, width: 1.5)
                        : context.isPaper
                        ? Border.all(color: CodaTheme.paperInk)
                        : null,
                  ),
                  child: ClipRect(child: _cover(context, side)),
                ),
                if (header.actions != null)
                  PositionedDirectional(
                    end: 0,
                    bottom: 0,
                    child: _placed(context, CodaPlace.cover),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: side),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      end: CodaTheme.pageInset - 6,
                    ),
                    child: _details(context),
                  ),
                  if (header.actions != null)
                    // The glyphs stand on the line the cover ends at.
                    Transform.translate(
                      offset: const Offset(0, 8),
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: _placed(context, CodaPlace.icons),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The lines about a page, each from its start.
class _Details extends StatelessWidget {
  const _Details({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DetailsAtStart(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: children,
    ),
  );
}
