import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// Puts the queue's history under a heading with *Clear*, as Apple Music
/// does. [child] scrolls, with the next song at offset 0 and the songs heard
/// before it above that: the heading comes in as they are pulled into view,
/// and stays while they are.
class CodaQueueHistory extends StatefulWidget {
  const CodaQueueHistory({
    super.key,
    required this.foreground,
    required this.onClear,
    required this.child,
  });

  final Color foreground;

  /// Null where nothing was recorded, as with an album in its order.
  final VoidCallback? onClear;
  final Widget child;

  /// The room the heading takes over the oldest song.
  static const headingHeight = 36.0;

  @override
  State<CodaQueueHistory> createState() => _CodaQueueHistoryState();
}

class _CodaQueueHistoryState extends State<CodaQueueHistory> {
  final _offset = ValueNotifier<double>(0);

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  bool _follow(ScrollMetrics metrics) {
    // Pulled beyond the oldest song, or with no history at all, the list
    // only stretches.
    if (metrics.axis == Axis.vertical) {
      _offset.value = math.max(metrics.pixels, metrics.minScrollExtent);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final list = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _follow(notification.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) => _follow(notification.metrics),
        child: widget.child,
      ),
    );
    return ValueListenableBuilder<double>(
      valueListenable: _offset,
      child: list,
      builder: (context, offset, list) {
        final shown = (-offset / CodaQueueHistory.headingHeight).clamp(
          0.0,
          1.0,
        );
        // Rows leave softly under the bar, or under the heading.
        final passed = (offset.abs() / 16).clamp(0.0, 1.0);
        final edge = CodaQueueHistory.headingHeight * shown;
        return Stack(
          children: [
            Positioned.fill(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (bounds) {
                  final height = math.max(bounds.height, 1.0);
                  final from = (edge / height).clamp(0.0, 1.0);
                  final to = ((edge + (paper ? 0.5 : 14)) / height).clamp(
                    from,
                    1.0,
                  );
                  final hidden = Colors.white.withValues(alpha: 1 - passed);
                  return LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, from, to, 1],
                    colors: [hidden, hidden, Colors.white, Colors.white],
                  ).createShader(bounds);
                },
                child: list,
              ),
            ),
            if (shown > 0)
              PositionedDirectional(
                top: 0,
                start: 28,
                end: 20,
                height: CodaQueueHistory.headingHeight,
                child: IgnorePointer(
                  ignoring: shown < 0.5,
                  child: Opacity(
                    opacity: paper ? 1 : shown,
                    child: _heading(context),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _heading(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final fg = widget.foreground;
    final onClear = widget.onClear;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              context.l10n.queueHistory,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.titleMedium?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        if (onClear != null)
          TextButton(
            key: const ValueKey('queue-history-clear'),
            style: TextButton.styleFrom(
              foregroundColor: fg,
              minimumSize: const Size(44, CodaQueueHistory.headingHeight),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: type.bodyMedium,
            ),
            onPressed: onClear,
            child: Text(
              context.l10n.dialogClear,
              semanticsLabel: context.l10n.queueHistoryClear,
            ),
          ),
      ],
    );
  }
}
