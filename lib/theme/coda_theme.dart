import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/theme/coda_tint.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// Coda's palette and measures: the Music app of iOS 9 over Mornye's
/// Cupertino wiring. Paper mode shares the measures and swaps the palette
/// for the sixteen grays an e-ink panel can hold.
abstract final class CodaTheme {
  /// The tint of the iOS 9 Music app.
  static const pink = Color(0xffff2d55);

  /// Text and glyphs in paper mode.
  static const paperInk = Color(0xff000000);

  /// Secondary text in paper mode. Lighter grays dither on e-ink.
  static const paperSecondary = Color(0xff333333);

  /// Hairlines in paper mode, a full step darker than on a lit screen.
  static const paperLine = Color(0xff777777);

  /// The navigation bar below the status bar, and the tab bar above the
  /// home indicator.
  static const double navBarHeight = 44;
  static const double tabBarHeight = 53;

  /// The strip above the tab bar with the song that plays.
  static const double miniPlayerHeight = 44;

  /// The margin of titles, rows and shelves from the page's edge.
  static const double pageInset = 15;

  static Color accentColor(MornyeAccent accent, Brightness brightness) =>
      switch (accent) {
        MornyeAccent.pink => pink,
        MornyeAccent.red => const Color(0xffff3b30),
        MornyeAccent.orange => const Color(0xffff9500),
        MornyeAccent.purple =>
          brightness == Brightness.dark
              ? const Color(0xff7d7aff)
              : const Color(0xff5856d6),
        // The iOS 9 green, teal and blue do not read as text on white.
        _ => MornyeTheme.accentColor(accent, brightness),
      };

  static final tokens = MornyeTheme.tokens.copyWith(
    radiusBadge: 2,
    radiusThumb: 0,
    radiusCover: 0,
    radiusControl: Corners.control,
    radiusCard: Corners.card,
    radiusSheet: Corners.panel,
    rowPaddingH: pageInset,
    rowPaddingV: 9,
    trackRowPaddingV: 9,
    headerSubtitleSize: 17,
  );

  /// iOS 9's grays on a phone. A computer keeps the window grays of its
  /// platform and takes only the accent.
  static ColorScheme scheme(ColorScheme base, {required bool desktop}) {
    if (desktop) return base.copyWith(onPrimary: Colors.white);
    final dark = base.brightness == Brightness.dark;
    return base.copyWith(
      onPrimary: Colors.white,
      onSecondary: Colors.white,
      onSurfaceVariant: dark
          ? const Color(0xff98989f)
          : const Color(0xff7c7c81),
      outline: dark ? const Color(0xff98989f) : const Color(0xff8e8e93),
      outlineVariant: dark ? const Color(0xff333336) : const Color(0xffc8c7cc),
      surfaceContainer: dark
          ? const Color(0xff1c1c1e)
          : const Color(0xfff7f7f7),
      surfaceContainerHighest: dark
          ? const Color(0xff3a3a3c)
          : const Color(0xffe4e4e6),
    );
  }

  static ColorScheme paperScheme(ColorScheme base) => base.copyWith(
    brightness: Brightness.light,
    primary: paperInk,
    onPrimary: Colors.white,
    primaryContainer: const Color(0xffeeeeee),
    onPrimaryContainer: paperInk,
    secondary: paperInk,
    onSecondary: Colors.white,
    secondaryContainer: const Color(0xffeeeeee),
    onSecondaryContainer: paperInk,
    tertiary: paperInk,
    onTertiary: Colors.white,
    tertiaryContainer: const Color(0xffeeeeee),
    onTertiaryContainer: paperInk,
    error: paperInk,
    onError: Colors.white,
    errorContainer: const Color(0xffeeeeee),
    onErrorContainer: paperInk,
    surface: Colors.white,
    onSurface: paperInk,
    surfaceDim: Colors.white,
    surfaceBright: Colors.white,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Colors.white,
    surfaceContainer: Colors.white,
    surfaceContainerHigh: Colors.white,
    surfaceContainerHighest: const Color(0xffdddddd),
    onSurfaceVariant: paperSecondary,
    outline: paperSecondary,
    outlineVariant: paperLine,
    shadow: Colors.transparent,
    surfaceTint: Colors.transparent,
  );

  /// The fill of the navigation and tab bars.
  static Color barColor(BuildContext context) {
    if (context.isPaper) return Colors.white;
    if (CodaTint.of(context) case final tint?) return tint;
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xf0161618)
        : const Color(0xf0f8f8f8);
  }

  /// The hairline between a bar and the page.
  static Color barLine(BuildContext context) {
    if (context.isPaper) return paperInk;
    if (CodaTint.of(context) != null) {
      return Theme.of(context).colorScheme.outlineVariant;
    }
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff2c2c2e)
        : const Color(0xffb2b2b2);
  }

  /// The hairline's thickness: a device pixel, or a full point on paper,
  /// where a thinner line drops out.
  static double lineWidth(BuildContext context) => context.isPaper
      ? 1
      : 1 / MediaQuery.devicePixelRatioOf(context).clamp(1, 4);

  /// The gray of a tab that is not open.
  static Color inactiveTab(BuildContext context) =>
      context.isPaper ? paperSecondary : const Color(0xff929292);

  static TextStyle navTitle(BuildContext context) =>
      Theme.of(context).textTheme.bodyLarge!.copyWith(
        fontSize: 17,
        height: 1.25,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
      );

  /// The spaced capitals over a shelf, as in "NEW MUSIC".
  static TextStyle sectionTitle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium!.copyWith(
        fontSize: 14,
        height: 1.25,
        fontWeight: FontWeight.w500,
        letterSpacing: 2.2,
        color: Theme.of(context).colorScheme.onSurface,
      );

  /// The thin line under a section title or beside a cover.
  static TextStyle caption(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!.copyWith(
        fontSize: 12,
        height: 1.25,
        letterSpacing: 0,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );

  /// Uppercase for headings, left alone in scripts without capitals.
  static String caps(String text) => text.toUpperCase();
}
