import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The colors Coda takes from the cover that plays: the frosted fill of the
/// player, the status bar over it, and what stands on that fill.
///
/// Everything keeps the cover's hue. The fill is the cover's own color under
/// a veil, white in the light and black in the dark, and text moves away from
/// it only as far as it has to in order to be read.
@immutable
class CodaWash {
  const CodaWash({
    required this.fill,
    required this.ink,
    required this.dim,
    required this.accent,
  });

  /// The wash of a cover whose lower half averages to [cover].
  factory CodaWash.of(Color cover, Brightness brightness) {
    final fill = Color.lerp(vivid(cover), veilBase(brightness), veilOpacity)!;
    return CodaWash(
      fill: fill,
      ink: readable(fill, contrast: 11, maxSaturation: 0.3),
      dim: readable(fill, contrast: 4.5, maxSaturation: 0.25),
      accent: readable(fill, contrast: 4.5, maxSaturation: 0.85),
    );
  }

  /// Without a cover, or on paper: the page's own colors.
  factory CodaWash.plain(ColorScheme scheme) => CodaWash(
    fill: scheme.surface,
    ink: scheme.onSurface,
    dim: scheme.onSurfaceVariant,
    accent: scheme.primary,
  );

  final Color fill;

  /// Titles.
  final Color ink;

  /// Second lines, clocks and quiet glyphs.
  final Color dim;

  /// Links and buttons, the cover's color where it has one.
  final Color accent;

  /// How much of the veil lies over the blurred cover.
  static const veilOpacity = 0.55;

  static Color veilBase(Brightness brightness) =>
      brightness == Brightness.dark ? const Color(0xff08080a) : Colors.white;

  static Color veil(Brightness brightness) =>
      veilBase(brightness).withValues(alpha: veilOpacity);

  /// What a blur and a veil take out of a cover, put in beforehand. Shared by
  /// the backdrop's filter and the single color of the bars, so they match.
  static const vividMatrix = <double>[
    1.55, -0.50, -0.05, 0, 0, //
    -0.15, 1.20, -0.05, 0, 0, //
    -0.15, -0.50, 1.65, 0, 0, //
    0, 0, 0, 1, 0, //
  ];

  static Color vivid(Color color) {
    double row(int at) =>
        (vividMatrix[at] * color.r +
                vividMatrix[at + 1] * color.g +
                vividMatrix[at + 2] * color.b)
            .clamp(0.0, 1.0);
    return Color.from(alpha: 1, red: row(0), green: row(5), blue: row(10));
  }

  /// The hue of [ground], as far from its lightness as [contrast] asks.
  static Color readable(
    Color ground, {
    required double contrast,
    required double maxSaturation,
  }) {
    final hsl = HSLColor.fromColor(ground);
    final base = ground.computeLuminance();
    final darkens = base > 0.18;
    final saturation = math.min(hsl.saturation, maxSaturation);
    var result = darkens ? Colors.black : Colors.white;
    for (var step = 1; step <= 50; step++) {
      final lightness = darkens
          ? hsl.lightness * (1 - step / 50)
          : hsl.lightness + (1 - hsl.lightness) * step / 50;
      final color = HSLColor.fromAHSL(
        1,
        hsl.hue,
        saturation,
        lightness.clamp(0.0, 1.0),
      ).toColor();
      if (_contrast(base, color.computeLuminance()) >= contrast) {
        result = color;
        break;
      }
    }
    return result;
  }

  static double _contrast(double a, double b) =>
      (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);

  static CodaWash lerp(CodaWash a, CodaWash b, double t) => CodaWash(
    fill: Color.lerp(a.fill, b.fill, t)!,
    ink: Color.lerp(a.ink, b.ink, t)!,
    dim: Color.lerp(a.dim, b.dim, t)!,
    accent: Color.lerp(a.accent, b.accent, t)!,
  );

  @override
  bool operator ==(Object other) =>
      other is CodaWash &&
      other.fill == fill &&
      other.ink == ink &&
      other.dim == dim &&
      other.accent == accent;

  @override
  int get hashCode => Object.hash(fill, ink, dim, accent);
}

class CodaWashTween extends Tween<CodaWash> {
  CodaWashTween({super.begin, super.end});

  @override
  CodaWash lerp(double t) => CodaWash.lerp(begin!, end!, t);
}
