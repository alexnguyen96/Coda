import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// The thin line drawings of iOS 9, where later systems have heavier symbols.
enum CodaGlyph {
  shuffle(22, 15),
  repeat(22, 15),
  repeatOne(22, 15),
  repeatOnce(22, 15),
  autoplay(24, 11),
  mix(22, 15),
  grip(20, 10),
  info(22, 22);

  const CodaGlyph(this.width, this.height);

  final double width;
  final double height;
}

class CodaGlyphIcon extends StatelessWidget {
  const CodaGlyphIcon(this.glyph, {super.key, required this.color});

  final CodaGlyph glyph;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(glyph.width, glyph.height),
    // A hairline is lost on e-ink.
    painter: _GlyphPainter(glyph, color, context.isPaper ? 1.7 : 1.2),
  );
}

/// A mode's glyph on nothing, as iOS 9 has it: it takes the tint while the
/// mode is on, or a black plate on paper, where a tint says nothing.
class CodaGlyphButton extends StatelessWidget {
  const CodaGlyphButton({
    super.key,
    required this.glyph,
    required this.selected,
    required this.tooltip,
    required this.onPressed,
    required this.colorScheme,
  });

  final CodaGlyph glyph;
  final bool selected;
  final String tooltip;
  final VoidCallback? onPressed;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final plate = selected && context.isPaper;
    return Semantics(
      toggled: selected,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        icon: Container(
          width: 32,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: plate ? colorScheme.primary : null,
            borderRadius: BorderRadius.circular(5),
          ),
          child: CodaGlyphIcon(
            glyph,
            color: plate
                ? colorScheme.onPrimary
                : selected
                ? colorScheme.primary
                : colorScheme.onSurface.withValues(
                    alpha: context.isPaper ? 1 : 0.9,
                  ),
          ),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color, this.line);

  final CodaGlyph glyph;
  final Color color;
  final double line;

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      glyph != old.glyph || color != old.color || line != old.line;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = line
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    void head(double x, double y, {double back = -2.8}) => path
      ..moveTo(x + back, y - 2.7)
      ..lineTo(x, y)
      ..lineTo(x + back, y + 2.7);
    const top = 3.2, middle = 7.5, foot = 11.8, tip = 21.2;
    switch (glyph) {
      case CodaGlyph.shuffle:
        for (final (from, to) in [(top, foot), (foot, top)]) {
          path
            ..moveTo(0.8, from)
            ..lineTo(3.8, from)
            ..cubicTo(8.8, from, 10.2, to, 15.2, to)
            ..lineTo(tip, to);
          head(tip, to);
        }
      case CodaGlyph.repeat || CodaGlyph.repeatOne || CodaGlyph.repeatOnce:
        path
          ..moveTo(0.8, middle)
          ..lineTo(0.8, 6.4)
          ..quadraticBezierTo(0.8, top, 4, top)
          ..lineTo(tip, top)
          ..moveTo(tip, middle)
          ..lineTo(tip, 8.6)
          ..quadraticBezierTo(tip, foot, 18, foot)
          ..lineTo(0.8, foot);
        head(tip, top);
        head(0.8, foot, back: 2.8);
        if (glyph == CodaGlyph.repeatOne) {
          path
            ..moveTo(9.9, 6.3)
            ..lineTo(11.4, 5.4)
            ..lineTo(11.4, 9.7);
        } else if (glyph == CodaGlyph.repeatOnce) {
          // "1x": one more time.
          path
            ..moveTo(7.2, 6.3)
            ..lineTo(8.7, 5.4)
            ..lineTo(8.7, 9.7)
            ..moveTo(11.4, 6.9)
            ..lineTo(14.2, 9.7)
            ..moveTo(14.2, 6.9)
            ..lineTo(11.4, 9.7);
        }
      case CodaGlyph.autoplay:
        const c = 5.5;
        path.moveTo(12, c);
        for (final side in [-1.0, 1.0]) {
          double x(double from) => 12 + side * from;
          path
            ..cubicTo(x(2.8), 1.6, x(4.4), 0.8, x(6.4), 0.8)
            ..cubicTo(x(9.1), 0.8, x(11.2), 2.9, x(11.2), c)
            ..cubicTo(x(11.2), 8.1, x(9.1), 10.2, x(6.4), 10.2)
            ..cubicTo(x(4.4), 10.2, x(2.8), 9.4, 12, c);
        }
      case CodaGlyph.mix:
        for (final from in [top, foot]) {
          path
            ..moveTo(0.8, from)
            ..lineTo(3.8, from)
            ..cubicTo(8.8, from, 8.8, middle, 13.8, middle)
            ..lineTo(tip, middle);
        }
        head(tip, middle);
      case CodaGlyph.grip:
        for (final y in [1.0, 5.0, 9.0]) {
          path
            ..moveTo(0.6, y)
            ..lineTo(19.4, y);
        }
      case CodaGlyph.info:
        // A fine ring around an i with feet, as in iOS 7 to 9.
        path
          ..addOval(Rect.fromCircle(center: const Offset(11, 11), radius: 10.2))
          ..moveTo(9.2, 9.1)
          ..lineTo(11.3, 9.1)
          ..lineTo(11.3, 16)
          ..moveTo(8.9, 16)
          ..lineTo(13.7, 16);
        canvas.drawCircle(
          const Offset(11, 6),
          line * 0.95,
          Paint()..color = color,
        );
    }
    canvas.drawPath(path, pen);
  }
}
