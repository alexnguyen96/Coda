import 'package:material_ui/material_ui.dart';

/// One line of names a finger can pick from: [onTap] is given the place in
/// [data] that was under it.
class TapPlaceText extends StatelessWidget {
  const TapPlaceText(
    this.data, {
    super.key,
    required this.onTap,
    required this.style,
    this.padding = EdgeInsets.zero,
  });

  final String data;

  /// Null leaves the line plain text.
  final ValueChanged<int>? onTap;
  final TextStyle style;

  /// Room around the line that takes a finger too.
  final EdgeInsets padding;

  /// Laid out only for a tap: names of several scripts have no simpler order.
  int _placeAt(BuildContext context, double x) {
    final painter = TextPainter(
      text: TextSpan(text: data, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final place = painter
        .getPositionForOffset(Offset(x - padding.left, painter.height / 2))
        .offset;
    painter.dispose();
    return place;
  }

  @override
  Widget build(BuildContext context) {
    final text = Padding(
      padding: padding,
      child: Text(data, maxLines: 1, style: style),
    );
    final onTap = this.onTap;
    if (onTap == null || data.isEmpty) return text;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) =>
            onTap(_placeAt(context, details.localPosition.dx)),
        child: text,
      ),
    );
  }
}
