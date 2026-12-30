import 'package:material_ui/material_ui.dart';
import 'package:mornye/widgets/app_progress_indicator.dart';

/// A line of text over a bar.
class HandoverProgress extends StatelessWidget {
  const HandoverProgress({super.key, required this.label, this.done});

  final String label;
  final double? done;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label),
      const SizedBox(height: 16),
      AppProgressIndicator.linear(value: done, semanticsLabel: label),
    ],
  );
}
