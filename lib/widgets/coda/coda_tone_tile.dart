import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/cover_palette.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/coda/coda_span_card.dart';
import 'package:mornye/widgets/marked_name.dart';

/// A cover with its words under it on a panel of the cover's own color, and
/// a small round play button on its corner. Tiles stand side by side without
/// a gap, as the albums of For You did.
class CodaToneTile extends StatefulWidget {
  const CodaToneTile({
    super.key,
    required this.cover,
    required this.coverSource,
    required this.width,
    required this.title,
    required this.artist,
    required this.label,
    required this.onTap,
    this.detail = '',
    this.explicit = false,
    this.playing = false,
  });

  /// Fills a square.
  final Widget cover;

  /// Where the panel's color comes from.
  final String? coverSource;
  final double width;
  final String title;
  final String artist;

  /// The third and quietest line, as in "Alternative · 2014".
  final String detail;
  final bool explicit;

  /// Shows the pause sign in place of the play sign.
  final bool playing;

  /// What a screen reader says.
  final String label;
  final VoidCallback onTap;

  static const _button = 22.0;
  static const _title = TextStyle(
    fontSize: 12.5,
    height: 1.25,
    fontWeight: FontWeight.w400,
    letterSpacing: -0.1,
  );
  static const _artist = TextStyle(
    fontSize: 11.5,
    height: 1.25,
    fontWeight: FontWeight.w400,
  );
  static const _detail = TextStyle(
    fontSize: 10.5,
    height: 1.25,
    fontWeight: FontWeight.w400,
  );
  static const _padding = EdgeInsets.fromLTRB(9, 7, 7, 9);

  /// The height of a tile of this [width] with all of its lines.
  static double extentOf(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    var words = 0.0;
    for (final style in const [_title, _artist, _detail]) {
      words += (scaler.scale(style.fontSize!) * style.height!).ceilToDouble();
    }
    return width + words + _padding.vertical + 1;
  }

  @override
  State<CodaToneTile> createState() => _CodaToneTileState();
}

class _CodaToneTileState extends State<CodaToneTile> {
  Color? _lower;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(CodaToneTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverSource != widget.coverSource) _read();
  }

  void _read() {
    final source = widget.coverSource;
    _lower = source == null ? null : CoverPalette.peekLowerColor(source);
    if (source == null || _lower != null) return;
    unawaited(
      CoverPalette.resolveLowerColor(source).then((color) {
        if (!mounted || widget.coverSource != source || color == null) return;
        setState(() => _lower = color);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final scheme = Theme.of(context).colorScheme;
    final lower = _lower;
    final tone = paper
        ? const CodaCardTone(
            shade: Colors.white,
            ink: Colors.black,
            quiet: Color(0xff333333),
          )
        : lower == null
        // Until the cover has been read, and for a song without one.
        ? CodaCardTone(
            shade: scheme.surfaceContainerHighest,
            ink: scheme.onSurface,
            quiet: scheme.onSurfaceVariant,
          )
        : CodaCardTone.of(lower);
    Widget line(String text, TextStyle style, double opacity) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style.copyWith(color: tone.quiet.withValues(alpha: opacity)),
    );
    final tile = SizedBox(
      width: widget.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox.square(
            dimension: widget.width,
            child: Stack(
              fit: StackFit.expand,
              children: [
                widget.cover,
                PositionedDirectional(
                  end: 7,
                  bottom: 7,
                  child: CodaRoundBadge(
                    icon: widget.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: CodaToneTile._button,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              color: tone.shade,
              padding: CodaToneTile._padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MarkedName(
                    widget.title,
                    explicit: widget.explicit,
                    markColor: tone.ink,
                    style: CodaToneTile._title.copyWith(color: tone.ink),
                  ),
                  line(widget.artist, CodaToneTile._artist, 1),
                  if (widget.detail.isNotEmpty)
                    line(widget.detail, CodaToneTile._detail, paper ? 1 : 0.72),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return CodaPress(
      label: widget.label,
      onTap: widget.onTap,
      child: paper
          ? DecoratedBox(
              position: DecorationPosition.foreground,
              // Each tile draws the line to the next one.
              decoration: const BoxDecoration(
                border: BorderDirectional(
                  top: BorderSide(),
                  end: BorderSide(),
                  bottom: BorderSide(),
                ),
              ),
              child: tile,
            )
          : tile,
    );
  }
}
