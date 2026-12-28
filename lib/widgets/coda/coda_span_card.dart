import 'dart:async';
import 'dart:math' as math;

import 'package:material_color_utilities/hct/hct.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/cover_palette.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

/// The ink on a picture and the shade behind it, in the picture's own hue.
@immutable
class CodaCardTone {
  const CodaCardTone({
    required this.shade,
    required this.ink,
    required this.quiet,
  });

  /// Dark words on a pale picture and white ones on a dark one.
  factory CodaCardTone.of(Color lower) {
    final color = Hct.fromInt(lower.toARGB32());
    final pale = color.tone > 62;
    Color tone(double tone, double chroma) => Color(
      Hct.from(color.hue, math.min(color.chroma, chroma), tone).toInt(),
    );
    return pale
        ? CodaCardTone(
            shade: tone(math.max(color.tone, 82), 48),
            ink: tone(12, 24),
            quiet: tone(28, 40),
          )
        : CodaCardTone(
            shade: tone(math.min(color.tone, 14), 28),
            ink: Colors.white,
            quiet: tone(86, 14),
          );
  }

  /// Until the picture has been read.
  static const dark = CodaCardTone(
    shade: Color(0xff101012),
    ink: Colors.white,
    quiet: Color(0xffd9d9de),
  );

  final Color shade;
  final Color ink;

  /// Smaller words.
  final Color quiet;
}

/// Content whose picture is not a square: it takes the page from side to
/// side, with its name, a line about it and who made it on the picture.
class CodaSpanCard extends StatefulWidget {
  const CodaSpanCard({
    super.key,
    required this.picture,
    required this.title,
    this.pictureUrl,
    this.heading = '',
    this.description = '',
    this.byline = '',
    this.onTap,
    this.onMenu,
    this.action,
  });

  /// Fills its box.
  final Widget picture;

  /// Where the colors of the words come from.
  final String? pictureUrl;
  final String title;

  /// Said over the name, as in "NEW ALBUM".
  final String heading;
  final String description;
  final String byline;
  final VoidCallback? onTap;
  final ValueChanged<Offset>? onMenu;

  /// A round button at the end of the words.
  final Widget? action;

  static double heightFor(double width) => math.min(width / 1.52, 380);

  /// Room for the words of paper mode, which stand under the picture.
  static double paperWords(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(76) + 20;

  static double extentOf(BuildContext context, double width) =>
      heightFor(width) + (context.isPaper ? paperWords(context) : 0);

  @override
  State<CodaSpanCard> createState() => _CodaSpanCardState();
}

class _CodaSpanCardState extends State<CodaSpanCard> {
  Color? _lower;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(CodaSpanCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pictureUrl != widget.pictureUrl) _read();
  }

  void _read() {
    final url = widget.pictureUrl;
    _lower = url == null ? null : CoverPalette.peekLowerColor(url);
    if (url == null || _lower != null) return;
    unawaited(
      CoverPalette.resolveLowerColor(url).then((color) {
        if (!mounted || widget.pictureUrl != url || color == null) return;
        setState(() => _lower = color);
      }),
    );
  }

  String get _label => [
    for (final part in [
      widget.heading,
      widget.title,
      widget.description,
      widget.byline,
    ])
      if (part.isNotEmpty) part,
  ].join(', ');

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final tone = paper
        ? const CodaCardTone(
            shade: Colors.white,
            ink: CodaTheme.paperInk,
            quiet: CodaTheme.paperSecondary,
          )
        : _lower == null
        ? CodaCardTone.dark
        : CodaCardTone.of(_lower!);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = CodaSpanCard.heightFor(width);
        final picture = SizedBox(
          width: width,
          height: height,
          child: widget.picture,
        );
        final words = _Words(
          tone: tone,
          heading: widget.heading,
          title: widget.title,
          description: widget.description,
          byline: widget.byline,
          button: widget.action != null,
        );
        final action = widget.action;
        return SizedBox(
          height: CodaSpanCard.extentOf(context, width),
          child: Stack(
            children: [
              Positioned.fill(
                child: CodaPress(
                  onTap: widget.onTap,
                  onMenu: widget.onMenu,
                  label: _label,
                  child: paper
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            picture,
                            Expanded(child: words),
                          ],
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            picture,
                            // The picture melts into its own color under
                            // the words.
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    tone.shade.withValues(alpha: 0),
                                    tone.shade.withValues(alpha: 0.5),
                                    tone.shade.withValues(alpha: 0.82),
                                  ],
                                  stops: const [0.34, 0.66, 1],
                                ),
                              ),
                            ),
                            Align(
                              alignment: AlignmentDirectional.bottomStart,
                              child: words,
                            ),
                          ],
                        ),
                ),
              ),
              if (action != null)
                PositionedDirectional(end: 6, bottom: 4, child: action),
            ],
          ),
        );
      },
    );
  }
}

class _Words extends StatelessWidget {
  const _Words({
    required this.tone,
    required this.heading,
    required this.title,
    required this.description,
    required this.byline,
    required this.button,
  });

  final CodaCardTone tone;
  final String heading;
  final String title;
  final String description;
  final String byline;

  /// Keeps clear of the round button.
  final bool button;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final small = CodaTheme.caption(
      context,
    ).copyWith(fontSize: 10, letterSpacing: 0.2, color: tone.quiet);
    // The words stand on a picture of a fixed height.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: context.isPaper ? double.infinity : 1.35,
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          CodaTheme.pageInset,
          8,
          button ? 56 : CodaTheme.pageInset,
          13,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (heading.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  CodaTheme.caps(heading),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small,
                ),
              ),
            Text(
              CodaTheme.caps(title),
              maxLines: context.isPaper && description.isNotEmpty ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: CodaTheme.sectionTitle(
                context,
              ).copyWith(fontSize: 16, letterSpacing: 2.4, color: tone.ink),
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 3),
              Flexible(
                child: Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(
                    fontSize: 13,
                    height: 1.25,
                    letterSpacing: -0.1,
                    color: tone.ink.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ],
            if (byline.isNotEmpty) ...[
              const SizedBox(height: 7),
              Text(
                CodaTheme.caps(byline),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Several cards in the place of one, which a finger pages through.
class CodaSpanPager extends StatefulWidget {
  const CodaSpanPager({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<CodaSpanPager> createState() => _CodaSpanPagerState();
}

class _CodaSpanPagerState extends State<CodaSpanPager> {
  final _pages = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: CodaSpanCard.extentOf(context, width),
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.itemCount,
              onPageChanged: (page) => setState(() => _page = page),
              itemBuilder: widget.itemBuilder,
            ),
          ),
          if (widget.itemCount > 1)
            ExcludeSemantics(
              child: _Dots(count: widget.itemCount, at: _page),
            ),
        ],
      );
    },
  );
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.at});

  final int count;
  final int at;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i == at
                    ? scheme.onSurface
                    : context.isPaper
                    ? null
                    : scheme.onSurface.withValues(alpha: 0.22),
                border: context.isPaper
                    ? Border.all(color: scheme.onSurface)
                    : null,
              ),
            ),
        ],
      ),
    );
  }
}
