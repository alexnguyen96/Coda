import 'package:material_ui/material_ui.dart';
import 'package:mornye/utils/string_utils.dart' show formatClock;

/// How long a song is, in quiet figures at the end of its row. It stands
/// right before the row's last button, which every row of a list has in the
/// same width, so the lengths make one straight column.
class SongLength extends StatelessWidget {
  const SongLength(this.text, {super.key, this.color});

  /// Of a song of so many [seconds]; takes no room when they are not known.
  SongLength.seconds(int? seconds, {Key? key, Color? color})
    : this(
        seconds == null || seconds <= 0 ? '' : formatClock(seconds),
        key: key,
        color: color,
      );

  final String text;

  /// Null for the quiet color of the page.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: MediaQuery.textScalerOf(context).scale(28),
        ),
        child: Text(
          text,
          maxLines: 1,
          textAlign: TextAlign.end,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13,
            color: color ?? theme.colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
