import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// iOS 9's alert: a narrow plate with a centered title and message over flat
/// buttons, which hairlines part from it and from each other.
class CodaAlert extends StatelessWidget {
  const CodaAlert({
    super.key,
    this.icon,
    this.title,
    this.content,
    required this.actions,
    required this.sideBySide,
  });

  final Widget? icon;
  final Widget? title;
  final Widget? content;
  final List<Widget> actions;

  /// Whether the two [actions] fit next to each other.
  final bool sideBySide;

  static const double width = 270;

  /// The width of an alert that asks for more than a yes or a no.
  static const double wideWidth = 320;

  /// The room beside a label in a button.
  static const double _labelInset = 10;

  static TextStyle labelStyle(BuildContext context, {bool strong = false}) =>
      Theme.of(context).textTheme.bodyLarge!.copyWith(
        fontSize: 17,
        height: 1.2,
        fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
      );

  /// Whether [labels] fit in the halves of a plain alert, on one line each.
  static bool fits(BuildContext context, Iterable<String> labels) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    final style = labelStyle(context, strong: true);
    final fits = labels.every((label) {
      painter
        ..text = TextSpan(text: label, style: style)
        ..layout();
      return painter.width <= width / 2 - 2 * _labelInset - 1;
    });
    painter.dispose();
    return fits;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = context.isPaper;
    final dark = theme.brightness == Brightness.dark;
    final plain = content == null || content is Text;
    final line = BorderSide(
      color: paper ? CodaTheme.paperInk : scheme.outlineVariant,
      width: paper ? 1 : 0.5,
    );
    final corners = BorderRadius.circular(Corners.panel);
    final words = [
      if (icon case final icon?) Center(child: icon),
      if (title case final title?)
        DefaultTextStyle(
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge!.copyWith(
            fontSize: 17,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
          child: title,
        ),
      if (content case final content?)
        DefaultTextStyle(
          textAlign: plain ? TextAlign.center : TextAlign.start,
          style: theme.textTheme.bodyMedium!.copyWith(
            fontSize: paper || !plain ? 15 : 13,
            height: 1.3,
            color: scheme.onSurface,
          ),
          child: content,
        ),
    ];
    final buttons = [
      for (final action in actions) _CodaAlertCell(child: action),
    ];
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: plain ? width : wideWidth),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: corners,
            border: paper
                ? Border.all(color: CodaTheme.paperInk, width: 1.5)
                : null,
          ),
          child: Material(
            color: paper
                ? Colors.white
                : dark
                ? const Color(0xff2c2c2e)
                : const Color(0xfff9f9f9),
            borderRadius: corners,
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (words.isNotEmpty)
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, word) in words.indexed) ...[
                            if (i > 0) SizedBox(height: plain ? 4 : 12),
                            word,
                          ],
                        ],
                      ),
                    ),
                  ),
                if (sideBySide)
                  DecoratedBox(
                    decoration: BoxDecoration(border: Border(top: line)),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, button) in buttons.indexed)
                            Expanded(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: i == 0
                                      ? null
                                      : BorderDirectional(start: line),
                                ),
                                child: button,
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                else
                  for (final (i, button) in buttons.indexed)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: i == 0 && words.isEmpty
                            ? null
                            : Border(top: line),
                      ),
                      child: button,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tells a dialog action that it is a button of a [CodaAlert].
class _CodaAlertCell extends InheritedWidget {
  const _CodaAlertCell({required super.child});

  @override
  bool updateShouldNotify(_CodaAlertCell oldWidget) => false;
}

/// A button of a [CodaAlert]: its label in the tint, or in red where it
/// removes something, on the whole width it is given.
class CodaAlertButton extends StatelessWidget {
  const CodaAlertButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.destructive = false,
    this.strong = false,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final bool destructive;
  final bool strong;

  /// Whether [context] is a button's place in an alert.
  static bool within(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_CodaAlertCell>() != null;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    final color = onPressed == null
        ? scheme.onSurfaceVariant.withValues(alpha: paper ? 1 : 0.6)
        : destructive && !paper
        ? const Color(0xffff3b30)
        : scheme.primary;
    return CupertinoButton(
      onPressed: onPressed,
      padding: const EdgeInsets.symmetric(
        horizontal: CodaAlert._labelInset,
        vertical: 11,
      ),
      minimumSize: const Size(44, 44),
      borderRadius: BorderRadius.zero,
      pressedOpacity: paper ? 1 : 0.4,
      child: DefaultTextStyle(
        textAlign: TextAlign.center,
        style: CodaAlert.labelStyle(
          context,
          strong: strong,
        ).copyWith(color: color),
        child: IconTheme(
          data: IconThemeData(color: color, size: 20),
          child: child,
        ),
      ),
    );
  }
}
