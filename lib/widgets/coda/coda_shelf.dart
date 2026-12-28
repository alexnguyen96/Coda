import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/coda_tint.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/app_icon.dart';

/// The space between two covers, which stand almost edge to edge.
const double codaCoverGap = 3;

/// Gives under a finger as iOS 9 did: what is pressed pales.
class CodaPress extends StatefulWidget {
  const CodaPress({
    super.key,
    required this.child,
    this.onTap,
    this.onMenu,
    this.label,
  });

  final Widget child;
  final VoidCallback? onTap;

  /// Opens a menu at this place: a long press, or a second mouse button.
  final ValueChanged<Offset>? onMenu;

  /// What a screen reader says in place of what [child] says.
  final String? label;

  @override
  State<CodaPress> createState() => _CodaPressState();
}

class _CodaPressState extends State<CodaPress> {
  bool _pressed = false;
  Offset _at = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final onMenu = widget.onMenu;
    final press = Material(
      type: MaterialType.transparency,
      child: InkWell(
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        onTap: widget.onTap,
        onTapDown: (details) => _at = details.globalPosition,
        onLongPress: onMenu == null ? null : () => onMenu(_at),
        onSecondaryTapDown: (details) => _at = details.globalPosition,
        onSecondaryTap: onMenu == null ? null : () => onMenu(_at),
        // E-ink would redraw twice for every press.
        onHighlightChanged: context.isPaper
            ? null
            : (pressed) => setState(() => _pressed = pressed),
        child: AnimatedOpacity(
          opacity: _pressed ? 0.5 : 1,
          duration: Duration(milliseconds: _pressed ? 0 : 180),
          child: widget.child,
        ),
      ),
    );
    final label = widget.label;
    return label == null
        ? press
        : Semantics(
            button: true,
            label: label,
            excludeSemantics: true,
            onTap: widget.onTap,
            onLongPress: onMenu == null ? null : () => onMenu(_at),
            child: press,
          );
  }
}

/// The gray band over a shelf with its name in spaced capitals, as in
/// "NEW MUSIC >". The arrow says that it opens.
class CodaSectionBand extends StatelessWidget {
  const CodaSectionBand({
    super.key,
    required this.title,
    this.onOpen,
    this.trailing,
  });

  final String title;
  final VoidCallback? onOpen;

  /// A quiet word or a button at the end of the line.
  final Widget? trailing;

  static Color fill(BuildContext context) {
    if (context.isPaper) return Colors.white;
    if (CodaTint.of(context) case final tint?) {
      return Color.alphaBlend(Colors.black.withValues(alpha: 0.1), tint);
    }
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff131315)
        : const Color(0xfff7f7f8);
  }

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final scheme = Theme.of(context).colorScheme;
    final style = CodaTheme.sectionTitle(
      context,
    ).copyWith(fontWeight: paper ? FontWeight.w700 : null);
    final name = Row(
      children: [
        Flexible(
          child: Text(
            CodaTheme.caps(title),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (onOpen != null)
          Icon(
            CupertinoIcons.chevron_forward,
            size: 13,
            color: scheme.onSurface,
          ),
      ],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: fill(context),
        border: Border(
          top: BorderSide(
            color: paper ? CodaTheme.paperInk : scheme.outlineVariant,
            width: CodaTheme.lineWidth(context),
          ),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                button: onOpen != null,
                label: title,
                excludeSemantics: true,
                onTap: onOpen,
                child: CodaPress(
                  onTap: onOpen,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      CodaTheme.pageInset,
                      12,
                      8,
                      12,
                    ),
                    child: name,
                  ),
                ),
              ),
            ),
            if (trailing case final trailing?)
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  end: CodaTheme.pageInset,
                ),
                child: DefaultTextStyle.merge(
                  style: CodaTheme.caption(context),
                  child: trailing,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The small round button on a picture. It is drawn at 26 and pressed at 44.
class CodaRoundButton extends StatelessWidget {
  const CodaRoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 26,
    this.progress,
    this.glyph,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final double size;

  /// Draws a ring as far around as this, from 0 to 1.
  final double? progress;

  /// Stands in for [icon], such as a spinner.
  final Widget? glyph;

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final ink = paper ? Colors.black : const Color(0xff4a4a4c);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: onPressed,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: SizedBox.square(
                dimension: size,
                child: CustomPaint(
                  painter: _RoundPainter(
                    fill: paper ? Colors.white : const Color(0xd9f2f2f4),
                    ink: ink,
                    ring: progress,
                    outlined: paper,
                  ),
                  child: Center(
                    child:
                        glyph ?? AppIcon(icon, size: size * 0.48, color: ink),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundPainter extends CustomPainter {
  const _RoundPainter({
    required this.fill,
    required this.ink,
    required this.ring,
    required this.outlined,
  });

  final Color fill;
  final Color ink;
  final double? ring;
  final bool outlined;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawOval(box, Paint()..color = fill);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink;
    if (outlined) canvas.drawOval(box.deflate(0.5), line..strokeWidth = 1);
    if (ring case final ring?) {
      canvas.drawArc(
        box.deflate(1.25),
        -math.pi / 2,
        2 * math.pi * ring.clamp(0.02, 1),
        false,
        line..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_RoundPainter oldDelegate) =>
      fill != oldDelegate.fill ||
      ink != oldDelegate.ink ||
      ring != oldDelegate.ring ||
      outlined != oldDelegate.outlined;
}

/// How covers divide a line: three on a phone, more where there is room.
@immutable
class CodaCoverMeasure {
  const CodaCoverMeasure({required this.columns, required this.side});

  factory CodaCoverMeasure.of(double width) {
    final columns = math.max(3, (width / 150).floor());
    return CodaCoverMeasure(
      columns: columns,
      side: (width - codaCoverGap * (columns - 1)) / columns,
    );
  }

  final int columns;
  final double side;

  /// The height of a cover with the two lines under it.
  static double extent(BuildContext context, double side, {int lines = 2}) =>
      side + 6 + _captionHeight(context, lines) + 12;

  static double _captionHeight(BuildContext context, int lines) {
    final scaler = MediaQuery.textScalerOf(context);
    return (scaler.scale(12.5) * 1.3).ceilToDouble() +
        (lines > 1 ? (scaler.scale(12) * 1.3).ceilToDouble() : 0);
  }
}

/// The name of a cover and a second line, centered under it.
class CodaCoverCaption extends StatelessWidget {
  const CodaCoverCaption({
    super.key,
    required this.title,
    this.subtitle = '',
    this.explicit = false,
  });

  final String title;
  final String subtitle;
  final bool explicit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final caption = CodaTheme.caption(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: title),
                if (explicit) codaExplicitMark(scheme.onSurfaceVariant),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: caption.copyWith(
              fontSize: 12.5,
              height: 1.3,
              color: scheme.onSurface,
              fontWeight: context.isPaper ? FontWeight.w600 : null,
            ),
          ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: caption.copyWith(height: 1.3),
            ),
        ],
      ),
    );
  }
}

/// A square cover with its name and a second line centered under it.
class CodaCoverTile extends StatelessWidget {
  const CodaCoverTile({
    super.key,
    required this.cover,
    required this.title,
    required this.side,
    this.subtitle = '',
    this.explicit = false,
    this.round = false,
    this.onTap,
    this.onMenu,
    this.action,
    this.semanticLabel,
  });

  /// Fills its box.
  final Widget cover;
  final String title;
  final String subtitle;
  final double side;
  final bool explicit;

  /// A person, in a circle that leaves some air around it.
  final bool round;
  final VoidCallback? onTap;
  final ValueChanged<Offset>? onMenu;

  /// A button in the cover's corner, its own target beside the tile's.
  final Widget? action;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final picture = round
        ? Padding(
            padding: EdgeInsets.all(side * 0.06),
            child: ClipOval(child: SizedBox.expand(child: cover)),
          )
        : cover;
    final tile = CodaPress(
      onTap: onTap,
      onMenu: onMenu,
      label:
          semanticLabel ??
          [
            title,
            if (subtitle.isNotEmpty) subtitle,
            if (explicit) context.l10n.metadataExplicitValue,
          ].join(', '),
      child: SizedBox(
        width: side,
        child: Column(
          children: [
            SizedBox.square(dimension: side, child: picture),
            const SizedBox(height: 6),
            CodaCoverCaption(
              title: title,
              subtitle: subtitle,
              explicit: explicit,
            ),
          ],
        ),
      ),
    );
    final action = this.action;
    if (action == null) return tile;
    return Stack(
      children: [
        tile,
        PositionedDirectional(
          end: 0,
          top: side - 44,
          child: Transform.translate(
            offset: Offset(
              Directionality.of(context) == TextDirection.rtl ? -4 : 4,
              4,
            ),
            child: action,
          ),
        ),
      ],
    );
  }
}

/// The small boxed E after a name.
InlineSpan codaExplicitMark(Color color) => WidgetSpan(
  alignment: PlaceholderAlignment.middle,
  child: Padding(
    padding: const EdgeInsetsDirectional.only(start: 4),
    child: Icon(Icons.explicit, size: 12, color: color),
  ),
);

/// Covers three across that run on to the side, in two lines where there are
/// enough of them.
class CodaCoverShelf extends StatelessWidget {
  const CodaCoverShelf({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.rows = 2,
    this.captionLines = 2,
    this.onLead,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index, double side)
  itemBuilder;

  /// The most lines of covers; one is enough for few of them.
  final int rows;
  final int captionLines;

  /// Told which cover leads the shelf as it scrolls.
  final ValueChanged<int>? onLead;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final measure = CodaCoverMeasure.of(constraints.maxWidth);
      final side = measure.side;
      final rows = itemCount >= measure.columns * 2 ? this.rows : 1;
      final extent = CodaCoverMeasure.extent(
        context,
        side,
        lines: captionLines,
      );
      final list = ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        itemCount: (itemCount / rows).ceil(),
        separatorBuilder: (_, _) => const SizedBox(width: codaCoverGap),
        itemBuilder: (context, column) => Column(
          children: [
            for (var row = 0; row < rows; row++)
              SizedBox(
                width: side,
                height: extent,
                child: column * rows + row < itemCount
                    ? itemBuilder(context, column * rows + row, side)
                    : null,
              ),
          ],
        ),
      );
      final onLead = this.onLead;
      return SizedBox(
        height: extent * rows,
        child: onLead == null
            ? list
            : NotificationListener<ScrollUpdateNotification>(
                onNotification: (scroll) {
                  onLead(
                    math.max(
                      0,
                      (scroll.metrics.pixels / (side + codaCoverGap)).round() *
                          rows,
                    ),
                  );
                  return false;
                },
                child: list,
              ),
      );
    },
  );
}

/// Every cover of a shelf, line under line, for a page that shows it whole.
/// It builds them all, so it is for shelves rather than libraries.
class CodaCoverGrid extends StatelessWidget {
  const CodaCoverGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.captionLines = 2,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index, double side)
  itemBuilder;
  final int captionLines;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final measure = CodaCoverMeasure.of(constraints.maxWidth);
      final extent = CodaCoverMeasure.extent(
        context,
        measure.side,
        lines: captionLines,
      );
      return Column(
        children: [
          for (var first = 0; first < itemCount; first += measure.columns)
            SizedBox(
              height: extent,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: codaCoverGap,
                children: [
                  for (
                    var index = first;
                    index < math.min(first + measure.columns, itemCount);
                    index++
                  )
                    SizedBox(
                      width: measure.side,
                      child: itemBuilder(context, index, measure.side),
                    ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// A line of a list: a square cover, two lines of text, and a button or two,
/// over a hairline that starts at the text.
class CodaListRow extends StatelessWidget {
  const CodaListRow({
    super.key,
    required this.title,
    this.subtitle = '',
    this.cover,
    this.round = false,
    this.number,
    this.explicit = false,
    this.tinted = false,
    this.trailing = const [],
    this.onTap,
    this.onMenu,
    this.last = false,
    this.coverSide = 44,
    this.coverWidth,
    this.subtitleLine,
    this.semanticLabel,
  });

  final String title;
  final String subtitle;
  final Widget? cover;
  final double coverSide;

  /// Wider than [coverSide] for the still of a video.
  final double? coverWidth;
  final bool round;

  /// Stands in for [subtitle], such as names that open pages.
  final Widget? subtitleLine;
  final String? semanticLabel;

  /// Its place in a chart.
  final int? number;
  final bool explicit;

  /// The song that plays, named in the tint.
  final bool tinted;
  final List<Widget> trailing;
  final VoidCallback? onTap;
  final ValueChanged<Offset>? onMenu;

  /// The last line has no hairline under it.
  final bool last;

  static double heightOf(BuildContext context) =>
      math.max(57, MediaQuery.textScalerOf(context).scale(37) + 18);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = context.isPaper;
    final cover = this.cover;
    final number = this.number;
    return SizedBox(
      height: heightOf(context),
      child: Row(
        children: [
          Expanded(
            child: CodaPress(
              onTap: onTap,
              onMenu: onMenu,
              label: semanticLabel,
              child: Row(
                children: [
                  if (cover != null) ...[
                    SizedBox(
                      width: coverWidth ?? coverSide,
                      height: coverSide,
                      child: round ? ClipOval(child: cover) : cover,
                    ),
                    const SizedBox(width: 11),
                  ],
                  if (number != null)
                    SizedBox(
                      width: MediaQuery.textScalerOf(context).scale(28),
                      child: Text(
                        '$number',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 16,
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  Expanded(
                    child: _Lined(
                      line: !last,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: title),
                                if (explicit)
                                  codaExplicitMark(scheme.onSurfaceVariant),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontSize: 16.5,
                              height: 1.25,
                              letterSpacing: -0.2,
                              fontWeight: paper ? FontWeight.w600 : null,
                              color: tinted ? scheme.primary : scheme.onSurface,
                            ),
                          ),
                          if (subtitleLine case final line?)
                            line
                          else if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: CodaTheme.caption(
                                context,
                              ).copyWith(fontSize: 13),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (trailing.isNotEmpty)
            _Lined(
              line: !last,
              child: Row(mainAxisSize: MainAxisSize.min, children: trailing),
            ),
        ],
      ),
    );
  }
}

class _Lined extends StatelessWidget {
  const _Lined({required this.line, required this.child});

  final bool line;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: line
          ? Border(
              bottom: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
                width: CodaTheme.lineWidth(context),
              ),
            )
          : null,
    ),
    child: SizedBox(height: double.infinity, child: child),
  );
}

/// The name over a group of search results, on the page itself: "Songs >".
class CodaPlainHeading extends StatelessWidget {
  const CodaPlainHeading({
    super.key,
    required this.title,
    this.onOpen,
    this.openLabel,
    this.trailing,
  });

  final String title;
  final VoidCallback? onOpen;
  final String? openLabel;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: math.max(44, MediaQuery.textScalerOf(context).scale(14) + 28),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              button: onOpen != null,
              label: openLabel ?? title,
              onTap: onOpen,
              excludeSemantics: true,
              child: CodaPress(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: CodaTheme.pageInset,
                  ),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          CodaTheme.caps(title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: CodaTheme.sectionTitle(context).copyWith(
                            fontSize: 13,
                            fontWeight: context.isPaper
                                ? FontWeight.w700
                                : null,
                          ),
                        ),
                      ),
                      if (onOpen != null)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 3),
                          child: Icon(
                            CupertinoIcons.chevron_forward,
                            size: 13,
                            color: scheme.onSurface,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A line of words behind a small glyph, as one searched for before.
class CodaTextRow extends StatelessWidget {
  const CodaTextRow({
    super.key,
    required this.text,
    this.icon,
    this.onTap,
    this.last = false,
    this.trailing,
  });

  final String text;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool last;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CodaPress(
      onTap: onTap,
      child: SizedBox(
        height: math.max(46, MediaQuery.textScalerOf(context).scale(20) + 24),
        child: Row(
          children: [
            if (icon case final icon?) ...[
              Icon(icon, size: 17, color: scheme.onSurfaceVariant),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: _Lined(
                line: !last,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontSize: 16,
                          letterSpacing: -0.2,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
