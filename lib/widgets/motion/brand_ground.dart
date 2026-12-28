import 'package:material_ui/material_ui.dart';

/// The colors behind the notes on the app's icon: pink over orange at the
/// top, blue over turquoise at the bottom. Drawn, so it is sharp at any size;
/// `scripts/build_brand_art.py` makes the launcher icons from the same ones.
abstract final class BrandGround {
  static const _above = LinearGradient(
    colors: [
      Color(0xFFC94DEB),
      Color(0xFFEA509E),
      Color(0xFFFF6552),
      Color(0xFFFF6B4A),
    ],
  );
  static const _below = LinearGradient(
    colors: [
      Color(0xFF3A96FB),
      Color(0xFF27B9EE),
      Color(0xFF2BE0DA),
      Color(0xFF45DCCB),
    ],
  );

  /// How much of the lower colors shows, from the top down.
  static const _blend = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color(0x00000000),
      Color(0x2E000000),
      Color(0xD0000000),
      Color(0xFF000000),
    ],
    stops: [0.08, 0.34, 0.68, 0.95],
  );

  /// The notes on it.
  static const mark = Colors.white;

  /// Fills [tile], see-through by [opacity].
  static void paint(Canvas canvas, RRect tile, {double opacity = 1}) {
    if (opacity <= 0 || tile.isEmpty) return;
    final box = tile.outerRect;
    canvas
      ..saveLayer(
        box.inflate(1),
        Paint()..color = Color.fromRGBO(0, 0, 0, opacity.clamp(0.0, 1.0)),
      )
      ..drawRRect(tile, Paint()..shader = _above.createShader(box))
      ..saveLayer(box, Paint()..blendMode = BlendMode.srcATop)
      ..drawRect(box, Paint()..shader = _below.createShader(box))
      ..drawRect(
        box,
        Paint()
          ..shader = _blend.createShader(box)
          ..blendMode = BlendMode.dstIn,
      )
      ..restore()
      ..restore();
  }
}
