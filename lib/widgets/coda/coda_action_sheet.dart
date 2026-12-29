import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/app_motion.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/mornye_context_menu.dart';

/// Hands the menu inside an action sheet the bar that names its song.
class CodaMenuScope extends InheritedWidget {
  const CodaMenuScope({
    super.key,
    this.header,
    this.headerApart = false,
    required super.child,
  });

  final Widget? header;

  /// Whether [header] is a choice of its own, set apart from the rows by a
  /// heavy bar.
  final bool headerApart;

  static CodaMenuScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaMenuScope>();

  @override
  bool updateShouldNotify(CodaMenuScope oldWidget) =>
      header != oldWidget.header || headerApart != oldWidget.headerApart;
}

/// Opens a menu as the action sheet of iOS 9: the actions slide up from the
/// lower edge under a bar with the song they are about, over a Cancel button.
Future<T?> showCodaActionSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Widget? header,
  bool headerApart = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final still = MediaQuery.disableAnimationsOf(context);
  return navigator.push<T>(
    RawDialogRoute<T>(
      barrierColor: context.isPaper
          ? const Color(0x00000000)
          : const Color(0x66000000),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: still
          ? Duration.zero
          : MotionPace.duration(const Duration(milliseconds: 300)),
      transitionBuilder: (context, animation, _, child) => SlideTransition(
        position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(
          CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        ),
        child: child,
      ),
      pageBuilder: (context, _, _) => Semantics(
        scopesRoute: true,
        namesRoute: true,
        label: MaterialLocalizations.of(context).popupMenuLabel,
        explicitChildNodes: true,
        child: themes.wrap(
          CodaMenuScope(
            header: header,
            headerApart: headerApart,
            child: Builder(builder: builder),
          ),
        ),
      ),
    ),
  );
}

/// The sheet's two plates: the actions, then Cancel.
class CodaActionSheet extends StatelessWidget {
  const CodaActionSheet({
    super.key,
    this.header,
    this.quickActions = const [],
    required this.groups,
  });

  final Widget? header;
  final List<MornyeMenuAction> quickActions;
  final List<List<MornyeMenuAction>> groups;

  static final _shareGlyphs = {
    CupertinoIcons.share,
    CupertinoIcons.share_solid,
    CupertinoIcons.share_up,
    Icons.share,
    Icons.ios_share,
    Icons.share_outlined,
  };

  static bool _shares(MornyeMenuAction action) =>
      _shareGlyphs.contains(action.icon);

  @override
  Widget build(BuildContext context) {
    final scope = CodaMenuScope.maybeOf(context);
    final header = this.header ?? scope?.header;
    // The bar takes Share at its end. Without a bar it stays a row.
    final share = header == null
        ? null
        : quickActions.where(_shares).firstOrNull;
    final rows = [
      for (final action in quickActions)
        if (!identical(action, share)) action,
      for (final group in groups) ...group,
    ];
    final insets = MediaQuery.viewInsetsOf(context);
    final padding = MediaQuery.paddingOf(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          8 + padding.left,
          padding.top + 8,
          8 + padding.right,
          math.max(padding.bottom, 8) + insets.bottom,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: _Plate(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (header != null) ...[
                        _HeaderBar(header: header, share: share),
                        if (scope?.headerApart ?? false)
                          const _HeavyBar()
                        else
                          const _Line(),
                      ],
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          physics: context.isPaper
                              ? const ClampingScrollPhysics()
                              : const BouncingScrollPhysics(),
                          itemCount: rows.length,
                          separatorBuilder: (_, _) => const _Line(),
                          itemBuilder: (context, index) =>
                              _ActionRow(action: rows[index]),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _Plate(
                solid: true,
                child: _ActionRow(
                  bold: true,
                  action: MornyeMenuAction(
                    icon: null,
                    label: MaterialLocalizations.of(context).cancelButtonLabel,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Plate extends StatelessWidget {
  const _Plate({required this.child, this.solid = false});

  final Widget child;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paper = context.isPaper;
    final radius = BorderRadius.circular(13);
    final fill = paper
        ? Colors.white
        : dark
        ? Color(solid ? 0xff242426 : 0xe6242426)
        : Color(solid ? 0xffffffff : 0xebf9f9f9);
    final surface = Material(color: fill, child: child);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: paper
            ? Border.all(color: CodaTheme.paperInk, width: 1.5)
            : null,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: paper || solid
            ? surface
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: surface,
              ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line();

  @override
  Widget build(BuildContext context) => Divider(
    height: CodaTheme.lineWidth(context),
    thickness: CodaTheme.lineWidth(context),
    color: Theme.of(context).colorScheme.outlineVariant,
  );
}

/// Heavier and darker than the line between two rows.
class _HeavyBar extends StatelessWidget {
  const _HeavyBar();

  @override
  Widget build(BuildContext context) {
    final height = context.isPaper ? 3.0 : 2.0;
    return Divider(
      key: const ValueKey('coda-menu-heavy-bar'),
      height: height,
      thickness: height,
      color: context.isPaper
          ? CodaTheme.paperInk
          : Theme.of(context).brightness == Brightness.dark
          ? const Color(0xff5a5a5f)
          : const Color(0xffababb5),
    );
  }
}

/// The song's cover, name and artist, with Share at the end.
class _HeaderBar extends StatelessWidget {
  const _HeaderBar({required this.header, required this.share});

  final Widget header;
  final MornyeMenuAction? share;

  @override
  Widget build(BuildContext context) {
    final share = this.share;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
      child: Row(
        children: [
          Expanded(child: header),
          if (share != null)
            IconButton(
              key: const ValueKey('coda-menu-share'),
              tooltip: share.label,
              color: Theme.of(context).colorScheme.primary,
              icon: const Icon(CupertinoIcons.share, size: 24),
              onPressed: share.onPressed,
            )
          else
            const SizedBox(width: 8),
        ],
      ),
    );
  }
}

/// What a sheet is about: a small square cover with two lines beside it.
class CodaMenuHeader extends StatelessWidget {
  const CodaMenuHeader({
    super.key,
    required this.cover,
    required this.title,
    this.subtitle,
    this.caption,
    this.onTap,
  });

  final Widget cover;
  final String title;
  final String? subtitle;
  final String? caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final row = Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox.square(dimension: 48, child: cover),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodyLarge?.copyWith(
                  fontSize: 16,
                  color: scheme.onSurface,
                ),
              ),
              for (final line in [subtitle, caption])
                if (line != null && line.trim().isNotEmpty)
                  Text(
                    line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
    final onTap = this.onTap;
    if (onTap == null) return row;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: row,
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.action, this.bold = false});

  final MornyeMenuAction action;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final color = action.onPressed == null
        ? scheme.onSurfaceVariant
        : action.destructive && !context.isPaper
        ? CupertinoColors.systemRed.resolveFrom(context)
        : scheme.primary;
    final subtitle = action.subtitle?.trim() ?? '';
    return Semantics(
      selected: action.selected,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        minimumSize: const Size(double.infinity, 50),
        borderRadius: BorderRadius.zero,
        pressedOpacity: context.isPaper ? 1 : 0.4,
        onPressed: action.onPressed,
        child: Row(
          children: [
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    action.label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge?.copyWith(
                      fontSize: 19,
                      height: 1.2,
                      letterSpacing: -0.3,
                      color: color,
                      fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              width: 24,
              child: action.selected
                  ? Icon(CupertinoIcons.check_mark, size: 18, color: color)
                  : action.disclosure
                  ? Icon(CupertinoIcons.chevron_forward, size: 16, color: color)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
