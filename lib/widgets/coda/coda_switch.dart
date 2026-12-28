import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoColors, CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// Coda's switch, the white knob on a green track. On paper it is a box with
/// a tick, which says on and off without a color and redraws once.
class CodaSwitch extends StatelessWidget {
  const CodaSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  static const double _width = 50;
  static const double _height = 28;

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    final enabled = onChanged != null;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Semantics(
      label: semanticLabel,
      toggled: value,
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? () => onChanged(!value) : null,
            splashFactory: NoSplash.splashFactory,
            child: ExcludeSemantics(
              child: GestureDetector(
                onHorizontalDragEnd: !enabled
                    ? null
                    : (details) {
                        final speed = details.primaryVelocity ?? 0;
                        if (speed == 0) return;
                        final forward =
                            speed > 0 ==
                            (Directionality.of(context) == TextDirection.ltr);
                        if (forward != value) onChanged(forward);
                      },
                child: SizedBox(
                  width: 60,
                  height: 44,
                  child: Center(
                    child: context.isPaper
                        ? _box(context)
                        : _track(context, duration),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _track(BuildContext context, Duration duration) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: duration,
      width: _width,
      height: _height,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_height / 2),
        color: value
            ? CupertinoColors.systemGreen.resolveFrom(context)
            : dark
            ? const Color(0xff39393d)
            : const Color(0xffd9d9de),
      ),
      child: AnimatedAlign(
        duration: duration,
        curve: Curves.easeOut,
        alignment: value
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: const SizedBox.square(
          dimension: _height - 4,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }

  Widget _box(BuildContext context) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: value ? Colors.black : Colors.white,
      border: Border.all(width: 2),
      borderRadius: BorderRadius.circular(4),
    ),
    child: value
        ? const Icon(CupertinoIcons.checkmark, size: 18, color: Colors.white)
        : null,
  );
}
