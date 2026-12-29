import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Makes a text field easier to hit without drawing it larger. A touch
/// inside [child] that meets nothing else goes to the field in it, at the
/// nearest point of its line of text. Buttons beside the text keep theirs;
/// a mere picture there needs an [IgnorePointer] to let the touch through.
class FieldReach extends SingleChildRenderObjectWidget {
  const FieldReach({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFieldReach();
}

class _RenderFieldReach extends RenderProxyBox {
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTestChildren(result, position: position)) return true;
    final line = _line();
    if (line == null) return false;
    final near = Offset(
      position.dx.clamp(line.left, line.right),
      position.dy.clamp(line.top, line.bottom),
    );
    return result.addWithPaintOffset(
      offset: position - near,
      position: position,
      hitTest: (result, near) => super.hitTestChildren(result, position: near),
    );
  }

  /// Where the text stands, a little inside of its edges.
  Rect? _line() {
    final text = _textIn(this);
    if (text == null || !text.hasSize || text.size.shortestSide < 2) {
      return null;
    }
    return MatrixUtils.transformRect(
      text.getTransformTo(this),
      (Offset.zero & text.size).deflate(.5),
    );
  }

  static RenderEditable? _textIn(RenderObject object) {
    if (object is RenderEditable) return object;
    RenderEditable? found;
    object.visitChildren((child) => found ??= _textIn(child));
    return found;
  }
}
