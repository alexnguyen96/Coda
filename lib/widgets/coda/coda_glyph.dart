import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// The thin line drawings of iOS 9, where later systems have heavier symbols.
enum CodaGlyph {
  shuffle(22, 15),
  repeat(22, 15),
  repeatOne(22, 15),
  autoplay(24, 11),
  mix(22, 15),
  lock(13, 17),
  unlock(18, 17),
  grip(20, 10);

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
      case CodaGlyph.repeat || CodaGlyph.repeatOne:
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
      case CodaGlyph.lock || CodaGlyph.unlock:
        final open = glyph == CodaGlyph.unlock;
        final body = RRect.fromLTRBR(
          0.7,
          7.4,
          12.3,
          16.3,
          const Radius.circular(1.6),
        );
        path.addRRect(body);
        if (!open) canvas.drawRRect(body, Paint()..color = color);
        // Open, the shackle swings out to the side.
        final left = open ? 9.6 : 3.1;
        path
          ..moveTo(left, 7.4)
          ..lineTo(left, 4.3)
          ..arcToPoint(
            Offset(left + 6.8, 4.3),
            radius: const Radius.circular(3.4),
          )
          ..lineTo(left + 6.8, open ? 6.6 : 7.4);
      case CodaGlyph.grip:
        for (final y in [1.0, 5.0, 9.0]) {
          path
            ..moveTo(0.6, y)
            ..lineTo(19.4, y);
        }
    }
    canvas.drawPath(path, pen);
  }
}
