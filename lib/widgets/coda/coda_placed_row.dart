import 'package:material_ui/material_ui.dart';

/// A row whose children stand with their middles at [centers], each a part
/// of the row's width counted from its start.
class CodaPlacedRow extends StatelessWidget {
  const CodaPlacedRow({
    super.key,
    required this.height,
    required this.centers,
    required this.children,
  }) : assert(centers.length == children.length);

  final double height;
  final List<double> centers;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: CustomMultiChildLayout(
      delegate: _Places(centers, Directionality.of(context)),
      children: [
        for (final (index, child) in children.indexed)
          LayoutId(id: index, child: child),
      ],
    ),
  );
}

class _Places extends MultiChildLayoutDelegate {
  _Places(this.centers, this.direction);

  final List<double> centers;
  final TextDirection direction;

  @override
  void performLayout(Size size) {
    for (final (index, center) in centers.indexed) {
      final child = layoutChild(index, BoxConstraints.loose(size));
      final along = direction == TextDirection.rtl ? 1 - center : center;
      positionChild(
        index,
        Offset(
          // An end child as wide as its target stays inside the row.
          (size.width * along - child.width / 2).clamp(
            0.0,
            (size.width - child.width).clamp(0.0, double.infinity),
          ),
          (size.height - child.height) / 2,
        ),
      );
    }
  }

  @override
  bool shouldRelayout(_Places oldDelegate) =>
      oldDelegate.direction != direction ||
      oldDelegate.centers.length != centers.length ||
      [
        for (final (index, center) in centers.indexed)
          center != oldDelegate.centers[index],
      ].contains(true);
}
