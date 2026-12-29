import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoButton, CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_icons.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

export 'package:mornye/widgets/coda/coda_chrome.dart' show CodaBareControls;

/// Whether a page's header takes Coda's own form: on a phone or a tablet. A
/// computer keeps the header it had.
bool codaHeaders(BuildContext context) => context.isCoda && !isDesktopPlatform;

/// Where a page's buttons stand in the header iOS 9 gave an album.
enum CodaPlace {
  /// On the cover: what plays the page.
  cover,

  /// Beside the cover, or on a picture: the bare glyphs.
  icons,

  /// A row of its own over the songs: Shuffle.
  line,
}

/// Tells the buttons under it which of them to show. The header sets the same
/// buttons at each of its places, so a page says what it can do only once.
class CodaPlaced extends InheritedWidget {
  const CodaPlaced({
    super.key,
    required CodaPlace this.place,
    this.more = const [],
    this.moreCount = 0,
    this.whole = false,
    required super.child,
  });

  /// Ends the place, for a button that has found its own.
  const CodaPlaced.free({super.key, required super.child})
    : place = null,
      more = const [],
      moreCount = 0,
      whole = false;

  final CodaPlace? place;

  /// The bar's buttons, where they follow the page's.
  final List<Widget> more;
  final int moreCount;

  /// Whether this place has all the buttons, as on a picture without a cover
  /// or a row beside it.
  final bool whole;

  static CodaPlaced? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaPlaced>();

  /// Whether a button that is not among a [CodaActions] stays out: it has
  /// one place only, with the glyphs.
  static bool hides(BuildContext context) => switch (of(context)?.place) {
    CodaPlace.cover || CodaPlace.line => true,
    _ => false,
  };

  @override
  bool updateShouldNotify(CodaPlaced oldWidget) =>
      place != oldWidget.place ||
      more != oldWidget.more ||
      moreCount != oldWidget.moreCount ||
      whole != oldWidget.whole;
}

typedef CodaAction = ({IconData icon, String label, VoidCallback? onPressed});

/// What a page can do, set out as in iOS 9: Play on the cover, Shuffle in a
/// row over the songs, and the rest as bare glyphs beside the cover.
class CodaActions extends StatelessWidget {
  const CodaActions({
    super.key,
    this.play,
    this.shuffle,
    this.shuffleKey,
    this.icons = const [],
  });

  final CodaAction? play;
  final CodaAction? shuffle;
  final Key? shuffleKey;

  /// Buttons that draw themselves bare.
  final List<Widget> icons;

  /// A glyph's square where there is room for it.
  static const double cell = 42;

  Widget _glyph(CodaAction action, {Key? key}) => Builder(
    builder: (context) => IconButton(
      key: key,
      tooltip: action.label,
      onPressed: action.onPressed,
      icon: AppIcon(mornyeIconFor(action.icon), size: 21),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final placed = CodaPlaced.of(context);
    final play = this.play, shuffle = this.shuffle;
    switch (placed?.place) {
      case CodaPlace.cover:
        return play == null
            ? const SizedBox.shrink()
            : CodaRoundButton(
                icon: mornyeIconFor(play.icon),
                label: play.label,
                size: 30,
                onPressed: play.onPressed,
              );
      case CodaPlace.line:
        return shuffle == null
            ? const SizedBox.shrink()
            : _ShuffleLine(key: shuffleKey, action: shuffle);
      case CodaPlace.icons || null:
        final whole = placed?.whole ?? true;
        final more = placed?.more ?? const <Widget>[];
        final glyphs = [
          if (whole && play != null) _glyph(play),
          if (whole && shuffle != null) _glyph(shuffle, key: shuffleKey),
          ...icons,
        ];
        return CodaPlaced.free(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final count = glyphs.length + (placed?.moreCount ?? 0);
              return CodaSliverNavBar.bare(
                context,
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [...glyphs, ...more],
                ),
                cell: count == 0
                    ? cell
                    : math.min(cell, constraints.maxWidth / count),
              );
            },
          ),
        );
    }
  }
}

class _ShuffleLine extends StatelessWidget {
  const _ShuffleLine({super.key, required this.action});

  final CodaAction action;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Tooltip(
      message: action.label,
      excludeFromSemantics: true,
      child: CodaPress(
        onTap: action.onPressed,
        label: action.label,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CodaTheme.pageInset),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.symmetric(horizontal: codaHairline(context)),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      action.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        color: color,
                        fontWeight: context.isPaper ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  Icon(CupertinoIcons.shuffle, size: 19, color: color),
                  const SizedBox(width: 10),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The thin line between two parts of a page, or lighter on paper between
/// two rows of a list.
BorderSide codaHairline(BuildContext context, {bool row = false}) => BorderSide(
  color: context.isPaper && !row
      ? CodaTheme.paperInk
      : Theme.of(context).colorScheme.outlineVariant,
  width: CodaTheme.lineWidth(context),
);

/// A glyph with its name in the accent, without a plate behind them.
class CodaTextAction extends StatelessWidget {
  const CodaTextAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = onPressed == null
        ? scheme.onSurfaceVariant
        : CodaBareControls.colorOf(context) ?? scheme.primary;
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      minimumSize: const Size.square(44),
      pressedOpacity: context.isPaper ? 1 : 0.4,
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          AppIcon(icon, size: 20, color: color),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: context.isPaper ? FontWeight.w600 : FontWeight.w400,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
