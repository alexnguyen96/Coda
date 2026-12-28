import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Takes the color out of everything below while [on]: covers, flags, logos
/// and pictures alike. An e-ink screen dithers colors into a pattern, and
/// grays stay clean.
///
/// It stays in the tree when it is off, so turning paper mode on or off keeps
/// every page as it is.
class PaperGray extends SingleChildRenderObjectWidget {
  const PaperGray({super.key, required this.on, required super.child});

  final bool on;

  @override
  RenderPaperGray createRenderObject(BuildContext context) =>
      RenderPaperGray(on: on);

  @override
  void updateRenderObject(BuildContext context, RenderPaperGray renderObject) =>
      renderObject.on = on;
}

class RenderPaperGray extends RenderProxyBox {
  RenderPaperGray({required bool on}) : _on = on;

  /// How bright a color looks, on all three channels.
  static const ColorFilter filter = ColorFilter.matrix([
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0,
  ]);

  bool _on;
  set on(bool value) {
    if (_on == value) return;
    _on = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _on && child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_on) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushColorFilter(
      offset,
      filter,
      super.paint,
      oldLayer: layer as ColorFilterLayer?,
    );
  }
}
