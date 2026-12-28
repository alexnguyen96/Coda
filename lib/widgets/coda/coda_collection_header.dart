import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/cover_shape.dart';
import 'package:mornye/widgets/album_detail_header.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_picture_header.dart';
import 'package:mornye/widgets/collection_hero/collection_hero.dart'
    show HeroPictureKind;
import 'package:mornye/widgets/collection_hero/hero_scope.dart'
    show DetailsAtStart;

/// The side of the cover beside an album's name.
double codaHeaderCoverSize(double width) => (width * 0.345).clamp(104.0, 176.0);

/// The top of an album, a playlist or a song's page as iOS 9 had it: a bar, a
/// small cover with the name and the artist beside it, and one line with what
/// the page can do. A picture that is wider than tall, or that moves, takes
/// the whole width over the name instead.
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
  final spans = !header.squareArtwork || header.coverBuilder == null;
  double? ratioOf() {
    if (spans) return _movingRatio;
    final ratio = CoverShape.peek(header.paletteSource);
    return CoverShape.isWide(ratio) ? ratio : null;
  }

  return [
    CodaRevealBar(
      title: header.appBarTitle ?? header.title,
      always: header.appBarTitle != null || header.showTitleInAppBar,
      revealAt: (width, viewport) => switch (ratioOf()) {
        final ratio? => _spanHeight(width, viewport, ratio) + 36,
        null => 48,
      },
      leading: header.leading,
      actions: header.appBarActions ?? const [],
    ),
    SliverToBoxAdapter(
      child: spans
          ? _CollectionTop(header: header, ratio: _movingRatio)
          : CoverShapeBuilder(
              url: header.paletteSource,
              builder: (context, ratio) => _CollectionTop(
                header: header,
                ratio: CoverShape.isWide(ratio) ? ratio : null,
              ),
            ),
    ),
  ];
}

/// Moving covers come square or taller than wide. Their middle is shown.
const _movingRatio = 4 / 3;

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
    fontWeight: context.isPaper ? FontWeight.w700 : FontWeight.w500,
    color: Colors.white,
    shadows: context.isPaper
        ? null
        : const [Shadow(color: Color(0x59000000), blurRadius: 8)],
  );
}

class _CollectionTop extends StatelessWidget {
  const _CollectionTop({required this.header, required this.ratio});

  final AlbumDetailHeader header;

  /// The shape of a picture that takes the whole width; null leaves the
  /// cover beside the name.
  final double? ratio;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final ratio = this.ratio;
      final actions = header.actions;
      final top = ratio == null
          ? _beside(context, codaHeaderCoverSize(width))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: _spanHeight(
                    width,
                    MediaQuery.sizeOf(context).height,
                    ratio,
                  ),
                  child: ClipRect(child: header.background),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    CodaTheme.pageInset,
                    12,
                    CodaTheme.pageInset,
                    0,
                  ),
                  child: _details(context),
                ),
              ],
            );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          top,
          const SizedBox(height: 12),
          if (actions != null)
            CodaActionBar(child: actions)
          else
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CodaTheme.pageInset,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: codaHairline(context)),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _beside(BuildContext context, double side) => Padding(
    padding: const EdgeInsets.fromLTRB(
      CodaTheme.pageInset,
      12,
      CodaTheme.pageInset,
      0,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox.square(
          dimension: side,
          child: ClipRect(child: header.coverBuilder!(context, side)),
        ),
        const SizedBox(width: 12),
        Expanded(child: _details(context)),
      ],
    ),
  );

  Widget _details(BuildContext context) => _Details(
    children: [
      header.titlePlaceholder ??
          Semantics(
            header: true,
            child: Text(
              header.title,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: header.title.length > 40 ? 17 : 19,
                height: 1.2,
                fontWeight: context.isPaper ? FontWeight.w700 : FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
      ?header.subtitle,
      ?header.meta,
    ],
  );
}

/// The lines about a page, each from its start.
class _Details extends StatelessWidget {
  const _Details({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DetailsAtStart(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 3,
      children: children,
    ),
  );
}
