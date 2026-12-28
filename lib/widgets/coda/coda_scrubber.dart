import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/mornye_theme.dart';

/// The last five-second mark at [position]. E-ink redraws visibly, so the
/// clocks and the track step along with it in paper mode.
Duration paperPosition(Duration position) =>
    Duration(seconds: position.inSeconds - position.inSeconds % 5);

/// The scrubber of the iOS 9 player: a flat bar under the artwork from one
/// side of the screen to the other, and a thin needle hanging from it.
class CodaScrubber extends StatefulWidget {
  const CodaScrubber({
    super.key,
    required this.value,
    required this.max,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
  });

  /// The band a finger can grab. The bar's upper edge is its middle.
  static const double height = 44;

  static const double barHeight = 4;

  final double value;
  final double max;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<CodaScrubber> createState() => _CodaScrubberState();
}

class _CodaScrubberState extends State<CodaScrubber> {
  bool _held = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    final shade = scheme.brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    return SizedBox(
      height: CodaScrubber.height,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: CodaScrubber.barHeight + (paper ? 2 : 0),
          trackGap: 0,
          trackShape: const _FlatTrack(),
          thumbShape: _Needle(
            width: paper ? 4 : (_held ? 3 : 2),
            height: _held ? 22 : 16,
          ),
          overlayShape: SliderComponentShape.noOverlay,
          showValueIndicator: ShowValueIndicator.never,
        ),
        child: Slider(
          padding: EdgeInsets.zero,
          value: widget.value,
          max: widget.max,
          activeColor: paper ? scheme.primary : shade.withValues(alpha: 0.35),
          inactiveColor: paper
              ? const Color(0xffbbbbbb)
              : shade.withValues(alpha: 0.2),
          thumbColor: scheme.primary,
          onChanged: widget.onChanged,
          onChangeStart: (value) {
            setState(() => _held = true);
            widget.onChangeStart?.call(value);
          },
          onChangeEnd: (value) {
            setState(() => _held = false);
            widget.onChangeEnd?.call(value);
          },
        ),
      ),
    );
  }
}

/// Square ends, flush with both sides.
class _FlatTrack extends SliderTrackShape {
  const _FlatTrack();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final height = sliderTheme.trackHeight ?? 3;
    return Rect.fromLTWH(
      offset.dx,
      offset.dy + parentBox.size.height / 2,
      parentBox.size.width,
      height,
    );
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
    );
    final rtl = textDirection == TextDirection.rtl;
    final canvas = context.canvas;
    canvas.drawRect(
      track,
      Paint()..color = sliderTheme.inactiveTrackColor ?? Colors.black26,
    );
    canvas.drawRect(
      Rect.fromLTRB(
        rtl ? thumbCenter.dx : track.left,
        track.top,
        rtl ? track.right : thumbCenter.dx,
        track.bottom,
      ),
      Paint()..color = sliderTheme.activeTrackColor ?? Colors.black,
    );
  }
}

class _Needle extends SliderComponentShape {
  const _Needle({required this.width, required this.height});

  final double width;
  final double height;

  // The needle has no room of its own, or the track would stop short.
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => Size.zero;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    context.canvas.drawRect(
      Rect.fromLTWH(center.dx - width / 2, center.dy, width, height),
      Paint()..color = sliderTheme.thumbColor ?? Colors.black,
    );
  }
}
