import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoButton;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/album_detail_header.dart'
    show HeaderFilledButton;
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';

export 'package:mornye/widgets/coda/coda_chrome.dart' show CodaBareControls;

/// Whether a page's header takes Coda's own form: on a phone or a tablet. A
/// computer keeps the header it had.
bool codaHeaders(BuildContext context) => context.isCoda && !isDesktopPlatform;

/// What a page can do, in one line under its header: bare glyphs in the
/// accent, evenly apart, the ones with a name on them with twice the room.
class CodaActionRow extends StatelessWidget {
  const CodaActionRow({super.key, required this.children});

  final List<Widget> children;

  static const double height = 48;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final child in children)
        Expanded(
          key: child.key == null ? null : ValueKey(('slot', child.key)),
          flex: child is HeaderFilledButton ? 2 : 1,
          child: Center(child: child),
        ),
    ],
  );
}

/// The line of a page's actions between two hairlines. Buttons in it stand
/// bare, as on a bar.
class CodaActionBar extends StatelessWidget {
  const CodaActionBar({super.key, required this.child, this.lines = true});

  final Widget child;

  /// Off between a picture and a band, which are apart as they are.
  final bool lines;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CodaTheme.pageInset),
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: lines
            ? Border.symmetric(horizontal: codaHairline(context))
            : null,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: CodaActionRow.height),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: CodaSliverNavBar.bare(context, child),
          ),
        ),
      ),
    ),
  );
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
    final color = onPressed == null ? scheme.onSurfaceVariant : scheme.primary;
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
