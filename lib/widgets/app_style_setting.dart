import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/beta_badge.dart';
import 'package:mornye/widgets/settings_group.dart';

/// The names are the styles' own and stay as they are in every language.
String appStyleName(AppThemeStyle style) => switch (style) {
  AppThemeStyle.material => 'Material',
  AppThemeStyle.mornye => 'Mornye',
  AppThemeStyle.coda => 'Coda',
};

/// One row of Settings > Appearance > App Style.
class AppStyleItem extends ConsumerWidget {
  const AppStyleItem({super.key, required this.style, this.markIcon});

  final AppThemeStyle style;

  /// The mark of the style in use; null for the platform's.
  final IconData? markIcon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(themeProvider.select((t) => t.style)) == style;
    final markIcon = this.markIcon;
    return SettingsItem(
      title: appStyleName(style),
      subtitle: style == AppThemeStyle.coda
          ? context.l10n.appearanceStyleCodaSubtitle
          : null,
      titleTrailing: style == AppThemeStyle.mornye ? const BetaBadge() : null,
      icon: switch (style) {
        AppThemeStyle.material => Icons.palette_outlined,
        AppThemeStyle.mornye => Icons.music_note_outlined,
        AppThemeStyle.coda => CupertinoIcons.double_music_note,
      },
      trailing: markIcon == null
          ? SettingsChoiceMark(selected: selected)
          : SettingsChoiceMark(selected: selected, icon: markIcon),
      selected: selected,
      onTap: () => ref.read(themeProvider.notifier).setStyle(style),
      showDivider: style != AppThemeStyle.values.last,
    );
  }
}

/// Redraws the app for an e-ink screen, whichever style it wears.
class PaperModeSetting extends ConsumerWidget {
  const PaperModeSetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    key: const ValueKey('paper-mode'),
    icon: CupertinoIcons.book,
    title: context.l10n.appearancePaperMode,
    subtitle: context.l10n.appearancePaperModeSubtitle,
    value: ref.watch(themeProvider.select((theme) => theme.paperMode)),
    onChanged: ref.read(themeProvider.notifier).setPaperMode,
    showDivider: ref.watch(themeProvider.select((theme) => theme.paperMode)),
  );
}

/// Turns lists by pages while [PaperModeSetting] is on.
class PaperPagesSetting extends ConsumerWidget {
  const PaperPagesSetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(themeProvider.select((theme) => theme.paperMode))) {
      return const SizedBox.shrink();
    }
    return SettingsSwitchItem(
      key: const ValueKey('paper-pages'),
      icon: CupertinoIcons.doc_text,
      title: context.l10n.appearancePaperPages,
      subtitle: context.l10n.appearancePaperPagesSubtitle,
      value: ref.watch(themeProvider.select((theme) => theme.paperPages)),
      onChanged: ref.read(themeProvider.notifier).setPaperPages,
      showDivider: false,
    );
  }
}

/// Leaves the status bar and the small player in the cover's colors after
/// Coda's player closes.
class KeepPlayerColorSetting extends ConsumerWidget {
  const KeepPlayerColorSetting({super.key});

  /// The colors are Coda's on a phone or tablet, and paper has none.
  static bool applies(BuildContext context) =>
      context.isCoda && !context.isPaper && !isDesktopPlatform;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchItem(
    key: const ValueKey('keep-player-color'),
    icon: CupertinoIcons.paintbrush,
    title: context.l10n.appearanceKeepPlayerColor,
    subtitle: context.l10n.appearanceKeepPlayerColorSubtitle,
    value: ref.watch(themeProvider.select((theme) => theme.keepPlayerColor)),
    onChanged: ref.read(themeProvider.notifier).setKeepPlayerColor,
  );
}
