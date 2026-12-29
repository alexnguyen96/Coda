import 'dart:math' as math;
import 'dart:ui' show ImageFilter, SemanticsRole;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/theme/status_icons.dart';
import 'package:mornye/widgets/profile_avatar.dart';

/// The translucent fill of iOS 9's bars, with a hairline at [line]. Opaque
/// on paper and where [blur] is off.
class CodaBarSurface extends StatelessWidget {
  const CodaBarSurface({
    super.key,
    required this.child,
    required this.line,
    this.blur = true,
  });

  final Widget child;

  /// The edge the hairline is on: the one that faces the page.
  final VerticalDirection line;
  final bool blur;

  static final _filter = ImageFilter.blur(sigmaX: 20, sigmaY: 20);

  @override
  Widget build(BuildContext context) {
    final side = BorderSide(
      color: CodaTheme.barLine(context),
      width: CodaTheme.lineWidth(context),
    );
    final frosted = blur && !context.isPaper;
    final color = CodaTheme.barColor(context);
    final bar = DecoratedBox(
      decoration: BoxDecoration(
        color: frosted ? color.withValues(alpha: 0.86) : color.withAlpha(255),
        border: Border(
          top: line == VerticalDirection.up ? side : BorderSide.none,
          bottom: line == VerticalDirection.down ? side : BorderSide.none,
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    return frosted
        ? ClipRect(
            child: BackdropFilter(filter: _filter, child: bar),
          )
        : bar;
  }
}

/// Marks a bar whose buttons stand on it bare, without a plate of their own.
class CodaBareControls extends InheritedWidget {
  const CodaBareControls({
    super.key,
    this.trailing = false,
    this.color,
    this.cell,
    required super.child,
  });

  /// After the title, where no profile stands: Coda has it before the title.
  final bool trailing;

  /// Stands in for the accent, such as over a picture.
  final Color? color;

  /// The width of each button where several share a short line; null is the
  /// usual 44.
  final double? cell;

  static double? cellOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaBareControls>()?.cell;

  static Color? colorOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaBareControls>()?.color;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaBareControls>() != null;

  static bool trailsTitle(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<CodaBareControls>()
          ?.trailing ??
      false;

  @override
  bool updateShouldNotify(CodaBareControls oldWidget) =>
      trailing != oldWidget.trailing ||
      color != oldWidget.color ||
      cell != oldWidget.cell;
}

/// What the Mornye style draws as floating glass, in Coda: a flat plate with
/// small corners, outlined on paper, and nothing at all on a bar.
class CodaPlate extends StatelessWidget {
  const CodaPlate({
    super.key,
    required this.child,
    required this.radius,
    this.color,
  });

  final Widget child;
  final BorderRadius radius;
  final Color? color;

  /// The small corners of a control.
  static const double maxRadius = Corners.control;

  static Radius _small(Radius radius) =>
      Radius.circular(math.min(radius.x, maxRadius));

  @override
  Widget build(BuildContext context) {
    if (CodaBareControls.of(context)) return child;
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    final shape = BorderRadius.only(
      topLeft: _small(radius.topLeft),
      topRight: _small(radius.topRight),
      bottomLeft: _small(radius.bottomLeft),
      bottomRight: _small(radius.bottomRight),
    );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: shape,
        border: paper ? Border.all(color: CodaTheme.paperInk) : null,
      ),
      child: ClipRRect(
        borderRadius: shape,
        child: ColoredBox(
          color: paper
              ? Colors.white
              : color ??
                    (scheme.brightness == Brightness.dark
                        ? const Color(0xff1c1c1e)
                        : const Color(0xfff0f0f2)),
          child: child,
        ),
      ),
    );
  }
}

/// iOS 9's segmented control: segments outlined in the tint, the chosen one
/// filled with it.
class CodaSegmentedControl extends StatelessWidget {
  const CodaSegmentedControl({
    super.key,
    required this.labels,
    this.icons,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> labels;

  /// One before each label, which makes the control larger.
  final List<IconData>? icons;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  static TextStyle? labelStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.bodyMedium?.copyWith(fontSize: 13, height: 1.2, letterSpacing: 0);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final icons = this.icons;
    final height = icons == null
        ? math.max(29.0, scaler.scale(13) + 14)
        : math.max(36.0, scaler.scale(16) + 16);
    final style = icons == null
        ? labelStyle(context)
        : labelStyle(context)?.copyWith(fontSize: 16);
    const corner = Radius.circular(5);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // The control is lower than its target, which is a finger's.
    return SizedBox(
      height: math.max(44, height),
      child: Row(
        children: [
          for (final (index, label) in labels.indexed)
            Expanded(
              child: Semantics(
                button: true,
                inMutuallyExclusiveGroup: true,
                selected: index == selectedIndex,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(index),
                  child: Center(
                    child: CustomPaint(
                      painter: _SegmentPainter(
                        tint: scheme.primary,
                        filled: index == selectedIndex,
                        line: context.isPaper ? 1.5 : 1,
                        left: index == (rtl ? labels.length - 1 : 0)
                            ? corner
                            : Radius.zero,
                        right: index == (rtl ? 0 : labels.length - 1)
                            ? corner
                            : Radius.zero,
                      ),
                      child: Container(
                        height: height,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (icons != null) ...[
                              Icon(
                                icons[index],
                                size: 18,
                                color: index == selectedIndex
                                    ? scheme.onPrimary
                                    : scheme.primary,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: style?.copyWith(
                                  color: index == selectedIndex
                                      ? scheme.onPrimary
                                      : scheme.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One segment. Its outline runs half over its neighbor's, so that the line
/// between two of them is as thin as the one around.
class _SegmentPainter extends CustomPainter {
  const _SegmentPainter({
    required this.tint,
    required this.filled,
    required this.line,
    required this.left,
    required this.right,
  });

  final Color tint;
  final bool filled;
  final double line;
  final Radius left;
  final Radius right;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Rect.fromLTRB(
      left == Radius.zero ? 0 : line / 2,
      line / 2,
      size.width - (right == Radius.zero ? 0 : line / 2),
      size.height - line / 2,
    );
    final shape = RRect.fromRectAndCorners(
      box,
      topLeft: left,
      bottomLeft: left,
      topRight: right,
      bottomRight: right,
    );
    if (filled) canvas.drawRRect(shape, Paint()..color = tint);
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = line
        ..color = tint,
    );
  }

  @override
  bool shouldRepaint(_SegmentPainter oldDelegate) =>
      tint != oldDelegate.tint ||
      filled != oldDelegate.filled ||
      line != oldDelegate.line ||
      left != oldDelegate.left ||
      right != oldDelegate.right;
}

/// iOS 9's navigation bar over a page's list: its name in the middle, the
/// profile or a back arrow before it and the page's buttons after it.
class CodaSliverNavBar extends StatelessWidget {
  const CodaSliverNavBar({
    super.key,
    required this.title,
    this.leading,
    this.onBack,
    this.trailing,
    this.actions = const [],
    this.root = false,
    this.titleWidget,
    this.clear = false,
    this.overPicture = false,
  });

  /// Whether the page shows through, as while the colors of a cover start
  /// under the bar.
  final bool clear;

  /// Whether what shows through a [clear] bar is a picture, which takes
  /// white.
  final bool overPicture;

  final String title;

  /// Replaces the back arrow or the profile.
  final Widget? leading;
  final VoidCallback? onBack;
  final Widget? trailing;
  final List<Widget> actions;

  /// A tab's first page, which has the profile where others go back.
  final bool root;

  /// Stands in for the name, such as a control over the pages of a tab.
  final Widget? titleWidget;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final white = clear && overPicture ? Colors.white : null;
    final ink = white ?? scheme.primary;
    final trailing = this.trailing;
    final goesBack = ModalRoute.of(context)?.canPop ?? false;
    final start =
        leading ??
        (goesBack
            ? CodaBackButton(onPressed: onBack)
            : root
            ? const HomeProfileButton()
            : null);
    return SliverAppBar(
      pinned: true,
      toolbarHeight: CodaTheme.navBarHeight,
      centerTitle: true,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ink,
      iconTheme: IconThemeData(color: ink, size: 23),
      actionsIconTheme: IconThemeData(color: ink, size: 23),
      elevation: 0,
      scrolledUnderElevation: 0,
      automaticallyImplyLeading: false,
      titleSpacing: 4,
      leadingWidth: 48,
      systemOverlayStyle: statusIconsOver(
        white == null ? scheme.surface : Colors.black,
      ),
      leading: start == null
          ? null
          : bare(context, Center(child: start), color: white),
      title:
          titleWidget ??
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CodaTheme.navTitle(
              context,
            ).copyWith(color: white ?? scheme.onSurface),
          ),
      actions: [
        for (final action in actions)
          bare(context, Center(child: action), trailing: true, color: white),
        if (trailing != null)
          bare(context, Center(child: trailing), trailing: true),
        const SizedBox(width: 4),
      ],
      flexibleSpace: AnimatedOpacity(
        opacity: clear ? 0 : 1,
        duration: Duration(
          milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 180,
        ),
        child: const CodaBarSurface(
          line: VerticalDirection.down,
          child: SizedBox.expand(),
        ),
      ),
    );
  }

  /// [child]'s buttons in the accent, with no plate behind them. [color]
  /// stands in for the accent and [cell] for the width of a button, also in
  /// a group within [child].
  static Widget bare(
    BuildContext context,
    Widget child, {
    bool trailing = false,
    Color? color,
    double? cell,
  }) {
    final own = color ?? CodaBareControls.colorOf(context);
    final width = cell ?? CodaBareControls.cellOf(context);
    return CodaBareControls(
      trailing: trailing,
      color: own,
      cell: width,
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: own ?? Theme.of(context).colorScheme.primary,
            minimumSize: Size(width ?? 44, 44),
            maximumSize: width == null ? null : Size(width, 44),
            tapTargetSize: width == null
                ? null
                : MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.zero,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// The thin arrow back to the page before.
class CodaBackButton extends StatelessWidget {
  const CodaBackButton({super.key, this.onPressed, this.color});

  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
    color:
        color ??
        CodaBareControls.colorOf(context) ??
        Theme.of(context).colorScheme.primary,
    icon: Icon(
      Directionality.of(context) == TextDirection.rtl
          ? CupertinoIcons.chevron_forward
          : CupertinoIcons.chevron_back,
      size: 26,
    ),
    onPressed: onPressed ?? () => Navigator.maybePop(context),
  );
}

/// iOS 9's tab bar: an icon over a small label for each tab, the open one in
/// the tint. On paper, where a tint says nothing, a bar stands over it.
class CodaTabBar extends StatelessWidget {
  const CodaTabBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      role: SemanticsRole.tabBar,
      child: SizedBox(
        height: CodaTheme.tabBarHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, destination) in destinations.indexed)
              Expanded(
                child: _Tab(
                  destination: destination,
                  selected: index == selectedIndex,
                  color: index == selectedIndex
                      ? scheme.primary
                      : CodaTheme.inactiveTab(context),
                  paper: paper,
                  onTap: () {
                    if (index != selectedIndex) HapticFeedback.selectionClick();
                    onSelected(index);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.destination,
    required this.selected,
    required this.color,
    required this.paper,
    required this.onTap,
  });

  final NavigationDestination destination;
  final bool selected;
  final Color color;
  final bool paper;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    role: SemanticsRole.tab,
    selected: selected,
    button: true,
    label: destination.label,
    excludeSemantics: true,
    onTap: onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: paper && selected
              ? const Border(
                  top: BorderSide(color: CodaTheme.paperInk, width: 4),
                )
              : null,
        ),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: Column(
            children: [
              // Air between the hairline and the icons.
              const SizedBox(height: 8),
              IconTheme.merge(
                data: IconThemeData(color: color, size: 25),
                child: SizedBox(
                  height: 25,
                  child: Center(
                    child: selected
                        ? destination.selectedIcon ?? destination.icon
                        : destination.icon,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                destination.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontSize: 10,
                  height: 1.15,
                  letterSpacing: 0.1,
                  fontWeight: paper && selected
                      ? FontWeight.w700
                      : FontWeight.w400,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
