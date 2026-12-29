import 'package:flutter/widgets.dart';

/// Marks a page that has taken the color of its cover or its photo, as an
/// album and an artist have in iOS 9, with that color. Bars and bands on it go by it instead of by the
/// light or the dark.
class CodaTint extends InheritedWidget {
  const CodaTint({super.key, required this.color, required super.child});

  /// Null on a page in the app's own colors.
  final Color? color;

  static Color? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CodaTint>()?.color;

  /// The page of a cover that averages to [cover]: its hue, dark enough for
  /// white text and light enough to be told from black.
  static Color page(Color cover, Brightness brightness) {
    final color = HSLColor.fromColor(cover);
    var page = color
        .withSaturation((color.saturation * 0.5).clamp(0.0, 0.3))
        .withLightness(
          brightness == Brightness.dark
              ? 0.13 + color.lightness * 0.08
              : (0.27 + color.lightness * 0.2).clamp(0.0, 0.42),
        );
    // Yellow and green are brighter than blue at the same lightness.
    while (page.toColor().computeLuminance() > _brightest) {
      page = page.withLightness(page.lightness - 0.01);
    }
    return page.toColor();
  }

  /// The page of an artist whose photo averages to [photo]: near to black, as
  /// the photo fades into it, in the light and in the dark.
  static Color photoPage(Color photo) {
    final color = HSLColor.fromColor(photo);
    return color
        .withSaturation((color.saturation * 0.6).clamp(0.0, 0.32))
        .withLightness(0.07 + color.lightness * 0.09)
        .toColor();
  }

  /// White has a contrast of 5.5 on it, which leaves room for quiet text.
  static const _brightest = 0.14;

  @override
  bool updateShouldNotify(CodaTint oldWidget) => color != oldWidget.color;
}
