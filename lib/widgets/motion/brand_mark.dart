import 'package:material_ui/material_ui.dart';

/// The app's mark, a pair of notes under a leaning beam.
/// `scripts/build_brand_art.py` makes the icons from the same numbers.
///
/// Drawn rather than decoded, so it is sharp at any size and on screen in
/// the first frame that asks for it.
abstract final class BrandMark {
  /// Width over height of the mark's box, as in the supplied artwork.
  static const double aspectRatio = _width / _height;

  // The box, in a square of 100 with the notes in the middle of it.
  static const double _left = 31;
  static const double _top = 23;
  static const double _width = 38;
  static const double _height = 50;

  /// The notes are drawn on a square of 1000 and stand 192 to 731 across and
  /// 149 to 838 down there.
  static const double _unit = _width / (731 - 192);

  /// The beam with both stems, then the left and the right head. They overlap
  /// on the stems, so each can move by itself.
  static final List<Path> parts = [
    _placed(
      Path()
        ..moveTo(359, 229)
        ..lineTo(731, 149)
        ..lineTo(731, 560)
        ..lineTo(695, 560)
        ..lineTo(695, 316)
        ..lineTo(388, 378)
        ..lineTo(388, 560)
        ..lineTo(359, 560)
        ..close(),
    ),
    _placed(
      Path()
        ..moveTo(388, 430)
        ..lineTo(388, 745)
        ..cubicTo(388, 803, 350, 838, 283, 838)
        ..cubicTo(229, 838, 192, 808, 192, 763)
        ..cubicTo(192, 714, 232, 680, 291, 670)
        ..cubicTo(330, 663, 359, 655, 359, 622)
        ..lineTo(359, 430)
        ..close(),
    ),
    _placed(
      Path()
        ..moveTo(731, 430)
        ..lineTo(731, 672)
        ..cubicTo(731, 729, 693, 765, 626, 765)
        ..cubicTo(572, 765, 535, 735, 535, 690)
        ..cubicTo(535, 641, 575, 607, 634, 597)
        ..cubicTo(672, 590, 695, 581, 695, 549)
        ..lineTo(695, 430)
        ..close(),
    ),
  ];

  static final Path _still = shape();

  static Path _placed(Path path) => path.transform(
    (Matrix4.translationValues(50, 48, 0)
          ..scaleByDouble(_unit, _unit, 1, 1)
          ..translateByDouble(-461.5, -493.5, 0, 1))
        .storage,
  );

  /// The mark in a square of 100, its beam and its heads raised by [beam],
  /// [left] and [right]. One path whose parts all run the same way, so a
  /// see-through color shows no overlaps.
  static Path shape({double beam = 0, double left = 0, double right = 0}) =>
      Path()
        ..addPath(parts[0], Offset(0, -beam))
        ..addPath(parts[1], Offset(0, -left))
        ..addPath(parts[2], Offset(0, -right));

  /// Paints the mark [height] tall with its box's top left at [topLeft].
  /// A [blurSigma] above zero softens it, in logical pixels.
  static void paint(
    Canvas canvas,
    Offset topLeft,
    double height,
    Color color, {
    double blurSigma = 0,
  }) {
    if (height <= 0 || color.a == 0) return;
    final scale = height / _height;
    final paint = Paint()..color = color;
    if (blurSigma > 0.05) {
      // In the artwork's units, so the blur keeps its size as it scales.
      paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blurSigma / scale);
    }
    canvas
      ..save()
      ..translate(topLeft.dx, topLeft.dy)
      ..scale(scale)
      ..translate(-_left, -_top)
      ..drawPath(_still, paint)
      ..restore();
  }
}
