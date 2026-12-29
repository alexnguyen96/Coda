import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/theme_settings.dart';

/// The launcher icons: Coda's own and its notes in other hues, at one HCT
/// chroma and tone. Ids are shared with the native side.
enum AppIconVariant {
  // Artwork values, kept equal to android/.../values/app_icon_colors.xml and
  // the iOS AppIcon sets (test/launcher_icon_test.dart checks both).

  /// Adaptive, the default: Coda's own icon in the look of the home screen,
  /// light or dark, and [season] at Christmas. White notes on many colors, a
  /// picture of its own; the colors here are those the app opens in and of
  /// the mark inside it.
  brand('brand', 0xFFFFFFFF, 0xFFFF2D55),

  /// Coda's own icon in one look, whatever the home screen's is.
  light('light', 0xFFFFFFFF, 0xFFFF2D55),
  dark('dark', 0xFF141416, 0xFFFF2D55),
  teal('teal', 0xFF1E4E4F, 0xFFBBEBEC),
  green('green', 0xFF304E33, 0xFFC8EBC8),
  purple('purple', 0xFF4B4263, 0xFFE9DDFF),
  blue('blue', 0xFF324963, 0xFFD1E4FF),
  red('red', 0xFF673B36, 0xFFFFDAD5),
  orange('orange', 0xFF61401E, 0xFFFFDCBE),
  pink('pink', 0xFF643B48, 0xFFFFD8E2),
  ink('ink', 0xFF121616, 0xFFBBEBEC),

  /// A deep teal mark on white. Only ever a pick.
  white('white', 0xFFFFFFFF, 0xFF1E4E4F),

  /// The teal icon in a Santa hat, standing in snow. A drawing of its own.
  holiday('holiday', 0xFF1E4E4F, 0xFFBBEBEC),

  /// What [brand] is while the holiday snow is in season; never a pick.
  /// Android has the [holiday] drawing for it.
  season('season', 0xFF1E4E4F, 0xFFBBEBEC);

  const AppIconVariant(this.id, this.backgroundValue, this.markValue);

  final String id;
  final int backgroundValue;
  final int markValue;

  Color get background => Color(backgroundValue);
  Color get mark => Color(markValue);

  /// White notes on Coda's many colors, which have no one background.
  bool get manyColors => this == brand || this == light;

  /// One of the plain hues, which the app's color can lead to.
  bool get isHue => switch (this) {
    teal || green || purple || blue || red || orange || pink => true,
    brand || light || dark || ink || white || holiday || season => false,
  };

  /// The icons to pick from, Adaptive first.
  static List<AppIconVariant> get offered => [
    for (final icon in values)
      if (icon != season) icon,
  ];

  /// The brand icon for an unknown or missing id.
  static AppIconVariant fromId(String? id) => values.firstWhere(
    (icon) => icon.id == id,
    orElse: () => AppIconVariant.brand,
  );
}

/// Below this HCT chroma a color has no hue to follow; it gets the Ink icon.
const double kAppIconGreyChroma = 8;

double _hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

/// The icon of the nearest hue. The preset colors land on their own icon:
/// the two greens on Green, the two pinks on Pink, the teal on Teal.
AppIconVariant appIconForColor(Color color) {
  final hct = Hct.fromInt(color.toARGB32());
  if (hct.chroma < kAppIconGreyChroma) return AppIconVariant.ink;
  AppIconVariant? best;
  var bestDistance = double.infinity;
  for (final icon in AppIconVariant.values) {
    if (!icon.isHue) continue;
    final distance = _hueDistance(
      hct.hue,
      Hct.fromInt(icon.backgroundValue).hue,
    );
    if (distance < bestDistance) {
      best = icon;
      bestDistance = distance;
    }
  }
  return best ?? AppIconVariant.brand;
}

AppIconVariant appIconForAccent(MornyeAccent accent) => switch (accent) {
  MornyeAccent.red => AppIconVariant.red,
  MornyeAccent.orange => AppIconVariant.orange,
  MornyeAccent.green => AppIconVariant.green,
  MornyeAccent.teal => AppIconVariant.teal,
  MornyeAccent.blue => AppIconVariant.blue,
  MornyeAccent.purple => AppIconVariant.purple,
  MornyeAccent.pink => AppIconVariant.pink,
};

/// The icon for the app's color: the Mornye accent, else the wallpaper's
/// color while Dynamic Color is on and known, else the chosen seed color.
AppIconVariant matchingAppIcon(ThemeSettings theme, {Color? dynamicPrimary}) {
  if (theme.style == AppThemeStyle.coda) return AppIconVariant.brand;
  if (theme.style.isCupertino) {
    return appIconForAccent(theme.activeAccent);
  }
  if (theme.useDynamicColor && dynamicPrimary != null) {
    return appIconForColor(dynamicPrimary);
  }
  return appIconForColor(theme.seedColor);
}
