import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/widgets/account_logo.dart';

/// A service's mark as a line drawing in the ink of the page, so that it
/// stands among the Library's other icons as one of them.
class ServiceGlyph extends StatelessWidget {
  const ServiceGlyph(this.service, {super.key, required this.size});

  final LibraryService service;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _ServiceGlyphPainter(
      service,
      Theme.of(context).colorScheme.onSurface,
    ),
  );
}

class _ServiceGlyphPainter extends CustomPainter {
  const _ServiceGlyphPainter(this.service, this.color);

  final LibraryService service;
  final Color color;

  /// The drawings are made on a square of this side.
  static const _side = 26.0;
  static const _center = Offset(_side / 2, _side / 2);

  /// The three waves of Spotify's mark, the top one the longest.
  static final _waves = Path()
    ..moveTo(6.9, 9.9)
    ..cubicTo(10.6, 8.8, 15.8, 9.1, 19.4, 11.2)
    ..moveTo(7.5, 13.4)
    ..cubicTo(10.9, 12.5, 15, 12.8, 18.2, 14.6)
    ..moveTo(8.1, 16.7)
    ..cubicTo(11.1, 16, 14.3, 16.2, 17, 17.7);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.scale(size.width / _side, size.height / _side);
    switch (service) {
      case LibraryService.spotify:
        canvas
          ..drawCircle(_center, 10.2, line)
          ..drawPath(_waves, line);
      case LibraryService.appleMusic:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCircle(center: _center, radius: 10),
            const Radius.circular(5),
          ),
          line,
        );
        AccountLogo.appleMusic.paint(
          canvas,
          _center.translate(-.4, 0),
          12.2,
          ink: color,
        );
      case LibraryService.youtubeMusic:
        canvas.drawCircle(_center, 10.2, line);
        AccountLogo.youtubeMusic.paint(canvas, _center, 13, ink: color);
    }
  }

  @override
  bool shouldRepaint(_ServiceGlyphPainter oldDelegate) =>
      service != oldDelegate.service || color != oldDelegate.color;
}
