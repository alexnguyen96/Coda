import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';

/// The small boxed E after the name of something explicit.
InlineSpan explicitMark(
  BuildContext context, {
  double size = 12,
  Color? color,
}) => WidgetSpan(
  alignment: PlaceholderAlignment.middle,
  child: Padding(
    padding: EdgeInsetsDirectional.only(start: size / 3),
    child: Icon(
      Icons.explicit,
      size: size,
      color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
      semanticLabel: context.l10n.metadataExplicitValue,
    ),
  ),
);

/// A name on one line, with the small boxed E after it where it is explicit.
/// A long name is cut short before the mark, so that the mark stays: it is
/// what tells two editions of an album apart.
class MarkedName extends StatelessWidget {
  const MarkedName(
    this.name, {
    super.key,
    required this.explicit,
    this.centered = false,
    this.style,
    this.markColor,
  });

  final String name;
  final bool explicit;
  final bool centered;
  final TextStyle? style;

  /// For a name on a color of its own.
  final Color? markColor;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: centered ? TextAlign.center : null,
      style: style,
    );
    if (!explicit) return text;
    return Row(
      mainAxisAlignment: centered
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: [
        Flexible(child: text),
        Text.rich(explicitMark(context, color: markColor), style: style),
      ],
    );
  }
}
