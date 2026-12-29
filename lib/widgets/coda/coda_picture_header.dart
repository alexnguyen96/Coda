import 'dart:math' as math;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/coda_tint.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/theme/status_icons.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/sliver_layout_info_builder.dart';

/// The top of an artist's page as iOS 9 had it: a picture from side to side
/// under the bar that fades into the page, and at its foot the name in thin
/// white over a quiet line, with what the page can do at the end of that
/// line. The bar fills in once the picture has gone.
class CodaPictureHeader {
  const CodaPictureHeader({
    required this.title,
    required this.identity,
    required this.picture,
    this.badge,
    this.note,
    this.details,
    this.actions,
    this.leading,
    this.barTitle,
    this.barActions = const [],
  });

  final String title;

  /// The name on the picture, or a logo that stands for it.
  final Widget identity;

  /// Fills the box it is given.
  final Widget picture;

  /// A button over the name.
  final Widget? badge;

  /// A quiet line under the name, on the picture.
  final String? note;

  /// More lines, on the page under the picture.
  final Widget? details;

  /// The page's buttons, on the picture beside the name.
  final Widget? actions;
  final Widget? leading;

  /// Shown at all times in place of [title], such as a count of what is
  /// picked.
  final String? barTitle;
  final List<Widget> barActions;

  /// A picture that fades into its page is taller by about what fades.
  static double _height(double width, double viewport, {bool fades = true}) =>
      math.min(
        (width * (fades ? 0.92 : 0.72)).clamp(200.0, fades ? 460.0 : 380.0),
        math.max(180.0, viewport * 0.6),
      );

  List<Widget> slivers(BuildContext context) {
    final details = this.details;
    final below = SliverToBoxAdapter(
      child: details == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.all(CodaTheme.pageInset),
              child: details,
            ),
    );
    if (context.isPaper) {
      // A bar over a picture would have to be read off gray. It stands above
      // the picture here, and nothing fades.
      return [
        CodaRevealBar(
          title: barTitle ?? title,
          always: barTitle != null,
          revealAt: (width, viewport) =>
              _height(width, viewport, fades: false) - 30,
          leading: leading,
          actions: barActions,
        ),
        SliverLayoutInfoBuilder<double>(
          select: (constraints) => _height(
            constraints.crossAxisExtent,
            constraints.viewportMainAxisExtent,
            fades: false,
          ),
          builder: (context, height) => SliverToBoxAdapter(
            child: SizedBox(
              height: height,
              child: _Picture(header: this, under: false),
            ),
          ),
        ),
        below,
      ];
    }
    return [_bar(context), below];
  }

  Widget _bar(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    const bar = CodaTheme.navBarHeight;
    return SliverLayoutInfoBuilder<(double, bool)>(
      select: (constraints) {
        final height = _height(
          constraints.crossAxisExtent,
          constraints.viewportMainAxisExtent,
        );
        return (
          height,
          constraints.scrollOffset >= height - top - bar - bar / 2,
        );
      },
      builder: (context, layout) {
        final (height, collapsed) = layout;
        final scheme = Theme.of(context).colorScheme;
        final ink = collapsed ? scheme.primary : Colors.white;
        final still = MediaQuery.disableAnimationsOf(context);
        final fade = Duration(milliseconds: still ? 0 : 180);
        final shown = collapsed || barTitle != null;
        return SliverAppBar(
          pinned: true,
          stretch: !still,
          expandedHeight: height - top,
          toolbarHeight: bar,
          centerTitle: true,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          leadingWidth: 48,
          titleSpacing: 4,
          systemOverlayStyle: collapsed
              ? statusIconsOver(scheme.surface)
              : SystemUiOverlayStyle.light.copyWith(
                  statusBarColor: Colors.transparent,
                ),
          leading: CodaSliverNavBar.bare(
            context,
            Center(child: leading ?? const CodaBackButton()),
            color: ink,
          ),
          title: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: fade,
            child: Text(
              barTitle ?? title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: CodaTheme.navTitle(
                context,
              ).copyWith(color: collapsed ? scheme.onSurface : Colors.white),
            ),
          ),
          actions: [
            for (final action in barActions)
              CodaSliverNavBar.bare(
                context,
                Center(child: action),
                trailing: true,
                color: ink,
              ),
            const SizedBox(width: 4),
          ],
          flexibleSpace: Stack(
            fit: StackFit.expand,
            children: [
              FlexibleSpaceBar(
                collapseMode: CollapseMode.pin,
                stretchModes: const [StretchMode.zoomBackground],
                // A picture that moves rests while the bar covers it.
                background: TickerMode(
                  enabled: !collapsed,
                  child: _Picture(header: this, under: true),
                ),
              ),
              IgnorePointer(
                ignoring: !collapsed,
                child: AnimatedOpacity(
                  opacity: collapsed ? 1 : 0,
                  duration: fade,
                  child: const CodaBarSurface(
                    line: VerticalDirection.down,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The picture with the name at its foot. The shade [under] the bar keeps the
/// clock and the buttons legible.
class _Picture extends StatelessWidget {
  const _Picture({required this.header, required this.under});

  final CodaPictureHeader header;
  final bool under;

  /// How far the picture is gone, from its top to its foot.
  Gradient _shade(BuildContext context) {
    final top = Colors.black.withValues(alpha: under ? 0.42 : 0);
    final page = CodaTint.of(context);
    if (page == null) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0, 0.36, 0.5, 1],
        colors: [
          top,
          Colors.transparent,
          Colors.transparent,
          Colors.black.withValues(alpha: context.isPaper ? 0.85 : 0.66),
        ],
      );
    }
    final clear = page.withValues(alpha: 0);
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const [0, 0.3, 0.3, 0.48, 0.72, 0.9, 1],
      colors: [
        top,
        Colors.transparent,
        clear,
        clear,
        page.withValues(alpha: 0.62),
        page.withValues(alpha: 0.95),
        page,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        header.picture,
        // Taps reach the picture, which may open the viewer.
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: _shade(context)),
          ),
        ),
        PositionedDirectional(
          start: CodaTheme.pageInset,
          end: 6,
          bottom: 4,
          child: _foot(context),
        ),
      ],
    );
  }

  /// The name over a line that has the quiet words at its start and the
  /// buttons at its end. Without those words the buttons stand beside the
  /// name, or under it where the line is too short for both.
  Widget _foot(BuildContext context) {
    final note = header.note;
    final badge = header.badge;
    final actions = header.actions;
    final buttons = actions == null
        ? null
        : CodaSliverNavBar.bare(
            context,
            CodaPlaced(place: CodaPlace.icons, whole: true, child: actions),
            color: Colors.white,
          );
    final name = Padding(
      padding: EdgeInsets.only(bottom: note == null ? 5 : 0),
      child: header.identity,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (badge != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: badge,
            ),
          ),
        if (note == null)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [name, ?buttons],
          )
        else ...[
          Align(alignment: AlignmentDirectional.bottomStart, child: name),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: CodaActions.cell),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.2,
                      color: Colors.white.withValues(
                        alpha: context.isPaper ? 1 : 0.8,
                      ),
                    ),
                  ),
                ),
                ?buttons,
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// iOS 9's bar over a page that has its name further down: the name comes to
/// the bar once the page has scrolled past it.
class CodaRevealBar extends StatelessWidget {
  const CodaRevealBar({
    super.key,
    required this.title,
    required this.revealAt,
    this.always = false,
    this.leading,
    this.actions = const [],
    this.actionsBelow = false,
    this.clear = false,
    this.clearUntil,
  });

  /// Whether [actions] also stand further down on the page, so the bar has
  /// them only once those have gone.
  final bool actionsBelow;

  /// Whether the bar lets the page show through until it scrolls.
  final bool clear;

  /// How far a page scrolls under a [clear] bar that shows its picture. Null
  /// where there is only color to show, which goes at once.
  final double Function(double width, double viewport)? clearUntil;

  final String title;

  /// How far the page scrolls until its name has gone, in a page as wide and
  /// as tall as given.
  final double Function(double width, double viewport) revealAt;
  final bool always;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SliverLayoutInfoBuilder<(bool, bool)>(
    select: (constraints) => (
      always ||
          constraints.scrollOffset >=
              revealAt(
                constraints.crossAxisExtent,
                constraints.viewportMainAxisExtent,
              ),
      clear &&
          constraints.scrollOffset <
              (clearUntil?.call(
                    constraints.crossAxisExtent,
                    constraints.viewportMainAxisExtent,
                  ) ??
                  6),
    ),
    builder: (context, state) {
      final (shown, clear) = state;
      return CodaSliverNavBar(
        title: title,
        leading: leading,
        clear: clear,
        overPicture: clearUntil != null,
        actions: actionsBelow && !shown ? const [] : actions,
        titleWidget: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: Duration(
            milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 180,
          ),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CodaTheme.navTitle(context).copyWith(
              color: clear && clearUntil != null
                  ? Colors.white
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      );
    },
  );
}
