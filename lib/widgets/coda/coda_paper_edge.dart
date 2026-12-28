import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// The outline of a card, field or button on paper, where the light gray
/// that sets it off elsewhere comes out as speckle. Everywhere else [child]
/// is returned as it is.
class CodaPaperEdge extends StatelessWidget {
  const CodaPaperEdge({
    super.key,
    required this.radius,
    required this.child,
    this.ink = false,
  });

  final BorderRadius radius;
  final Widget child;

  /// Whether the outline is black, as a button's, and not a card's gray.
  final bool ink;

  /// The same outline for a box that already has a decoration.
  static BoxBorder? border(BuildContext context) =>
      context.isPaper ? Border.all(color: CodaTheme.paperLine) : null;

  @override
  Widget build(BuildContext context) => context.isPaper
      ? DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: ink ? CodaTheme.paperInk : CodaTheme.paperLine,
            ),
          ),
          child: child,
        )
      : child;
}
