import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';

/// Turns a list by whole pages instead of scrolling it.
///
/// An e-ink screen redraws a moving list many times over and leaves its ghost
/// behind. Here the list keeps still under the finger, and one swipe shows the
/// next page with a single redraw. A pull past the first line goes through, so
/// pulling to refresh works as ever.
class PaperScrollPhysics extends ClampingScrollPhysics {
  const PaperScrollPhysics({this.covered = 0, super.parent});

  /// How much of a vertical list lies under the bars and the status bar.
  final double covered;

  /// What stays on screen from one page to the next, about a row.
  static const double overlap = 48;

  /// How far each list has been pulled since the finger went down.
  static final _pulls = Expando<_Pull>();

  @override
  PaperScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      PaperScrollPhysics(covered: covered, parent: buildParent(ancestor));

  // Pages that snap, such as tabs, land at once.
  @override
  SpringDescription get spring =>
      const SpringDescription(mass: 0.05, stiffness: 20000, damping: 64);

  @override
  double carriedMomentum(double existingVelocity) => 0;

  /// Whether this decides where the list ends up. Physics laid over it that
  /// snap to their own places, as a dial's, need the finger to move them.
  static bool _turns(ScrollMetrics position) {
    if (position is! ScrollPosition) return false;
    ScrollPhysics? physics = position.physics;
    while (physics != null) {
      if (physics is PaperScrollPhysics) return true;
      if (physics.runtimeType != AlwaysScrollableScrollPhysics &&
          physics.runtimeType != RangeMaintainingScrollPhysics &&
          physics.runtimeType != ScrollPhysics) {
        return false;
      }
      physics = physics.parent;
    }
    return false;
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (!_turns(position)) return offset;
    final pull = _pulls[position] ??= _Pull();
    if (pull.from != position.pixels) {
      pull
        ..from = position.pixels
        ..distance = 0;
    }
    pull.distance += offset;
    final refreshing =
        pull.distance > 0 && position.pixels <= position.minScrollExtent;
    return refreshing ? offset : 0;
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final pull = _pulls[position];
    final distance = pull?.from == position.pixels ? pull!.distance : 0.0;
    pull?.distance = 0;
    if (position.outOfRange) {
      return _Turned(
        position.pixels
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble(),
      );
    }
    final double direction;
    if (velocity.abs() >= minFlingVelocity) {
      direction = velocity.sign;
    } else if (distance.abs() > kTouchSlop) {
      direction = -distance.sign;
    } else {
      return null;
    }
    final target = pageFrom(position, direction);
    return target == position.pixels ? null : _Turned(target);
  }

  /// Where a turn from [position] lands: 1 for the next page, -1 for the one
  /// before.
  double pageFrom(ScrollMetrics position, double direction) {
    final size = position.viewportDimension;
    final hidden = position.axis == Axis.vertical ? covered : 0;
    final page = math.max(size - hidden - overlap, size / 3);
    return (position.pixels + direction * page)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
  }
}

class _Pull {
  double? from;
  double distance = 0;
}

/// Is at its end from the first frame.
class _Turned extends Simulation {
  _Turned(this.target);

  final double target;

  @override
  double x(double time) => target;

  @override
  double dx(double time) => 0;

  @override
  bool isDone(double time) => true;
}

/// Lists on paper: no glow or stretch at the ends, a mark at the edge that
/// says how far down a page is, and pages that turn if [turnsPages].
class PaperScrollBehavior extends MaterialScrollBehavior {
  const PaperScrollBehavior({this.turnsPages = true});

  final bool turnsPages;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (!turnsPages) return const _SteadyScrollPhysics();
    final padding = MediaQuery.paddingOf(context);
    return PaperScrollPhysics(
      covered: padding.top + padding.bottom + CodaTheme.navBarHeight,
      parent: const RangeMaintainingScrollPhysics(),
    );
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) =>
      axisDirectionToAxis(details.direction) == Axis.horizontal ||
          Scrollable.maybeOf(context, axis: Axis.vertical) != null
      ? child
      : PaperPositionMark(child: child);

  @override
  bool shouldNotify(PaperScrollBehavior oldDelegate) =>
      turnsPages != oldDelegate.turnsPages;
}

/// Follows the finger, and stops where it lifts.
class _SteadyScrollPhysics extends ClampingScrollPhysics {
  const _SteadyScrollPhysics({super.parent});

  @override
  _SteadyScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _SteadyScrollPhysics(parent: buildParent(ancestor));

  @override
  double get minFlingVelocity => double.infinity;

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => position.outOfRange
      ? _Turned(
          position.pixels
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .toDouble(),
        )
      : null;
}

/// A black mark at the end edge of a list, as long as the part of the list on
/// screen. It never fades: a fade costs an e-ink screen several redraws.
class PaperPositionMark extends StatefulWidget {
  const PaperPositionMark({super.key, required this.child});

  final Widget child;

  static const double width = 3;

  @override
  State<PaperPositionMark> createState() => _PaperPositionMarkState();
}

class _PaperPositionMarkState extends State<PaperPositionMark> {
  final _metrics = ValueNotifier<ScrollMetrics?>(null);

  bool _follow(ScrollMetrics metrics, int depth) {
    if (depth == 0 && metrics.axis == Axis.vertical) {
      _metrics.value = metrics.copyWith();
    }
    return false;
  }

  @override
  void dispose() {
    _metrics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (moved) => _follow(moved.metrics, moved.depth),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (moved) => _follow(moved.metrics, moved.depth),
        child: CustomPaint(
          foregroundPainter: _MarkPainter(
            metrics: _metrics,
            // Under the bar of a page; a sheet has none.
            top: padding.top == 0 ? 0 : padding.top + CodaTheme.navBarHeight,
            bottom: padding.bottom,
            atLeft: Directionality.of(context) == TextDirection.rtl,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class _MarkPainter extends CustomPainter {
  _MarkPainter({
    required this.metrics,
    required this.top,
    required this.bottom,
    required this.atLeft,
  }) : super(repaint: metrics);

  final ValueNotifier<ScrollMetrics?> metrics;
  final double top;
  final double bottom;
  final bool atLeft;

  @override
  void paint(Canvas canvas, Size size) {
    final metrics = this.metrics.value;
    if (metrics == null || !metrics.hasContentDimensions) return;
    final range = metrics.maxScrollExtent - metrics.minScrollExtent;
    final track = size.height - top - bottom;
    if (range < 1 || track < 60) return;
    final length = math.max(
      24.0,
      track * metrics.viewportDimension / (range + metrics.viewportDimension),
    );
    final along = ((metrics.pixels - metrics.minScrollExtent) / range).clamp(
      0.0,
      1.0,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        atLeft ? 0 : size.width - PaperPositionMark.width,
        top + (track - length) * along,
        PaperPositionMark.width,
        length,
      ),
      Paint()..color = CodaTheme.paperInk,
    );
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      top != old.top ||
      bottom != old.bottom ||
      atLeft != old.atLeft ||
      metrics != old.metrics;
}
