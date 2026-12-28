import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/runtime_profile_provider.dart';
import 'package:mornye/theme/coda_tint.dart';
import 'package:mornye/theme/cover_palette.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/cached_cover_image.dart';
import 'package:mornye/widgets/settled_blur.dart';

/// Gives a whole page the color of its cover with everything on it in white,
/// as iOS 9 did an album. Without a cover, and on paper, the page keeps the
/// app's own colors.
class CodaCoverGround extends StatefulWidget {
  const CodaCoverGround({
    super.key,
    required this.source,
    this.previewSource,
    required this.child,
  });

  final String? source;

  /// The small copy of the cover the page was opened from.
  final String? previewSource;
  final Widget child;

  @override
  State<CodaCoverGround> createState() => _CodaCoverGroundState();
}

class _CodaCoverGroundState extends State<CodaCoverGround> {
  ThemeData? _base;
  Color? _page;
  late ThemeData _tinted;

  ThemeData _themeOf(BuildContext context, Color page) {
    final base = Theme.of(context);
    if (identical(base, _base) && page == _page) return _tinted;
    _base = base;
    _page = page;
    final dark = MornyeTheme.fromContext(context, brightness: Brightness.dark);
    Color over(double alpha) =>
        Color.alphaBlend(Colors.white.withValues(alpha: alpha), page);
    final line = over(0.2);
    return _tinted = dark.copyWith(
      scaffoldBackgroundColor: page,
      canvasColor: page,
      dividerColor: line,
      dividerTheme: dark.dividerTheme.copyWith(color: line),
      colorScheme: dark.colorScheme.copyWith(
        primary: Colors.white,
        onPrimary: page,
        surface: page,
        onSurfaceVariant: over(0.74),
        outline: over(0.6),
        outlineVariant: line,
        surfaceContainerLowest: page,
        surfaceContainerLow: over(0.04),
        surfaceContainer: over(0.08),
        surfaceContainerHigh: over(0.12),
        surfaceContainerHighest: over(0.18),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final preview = widget.previewSource;
    final brightness = Theme.of(context).brightness;
    final takes = !context.isPaper && source != null && source.isNotEmpty;
    return CoverSourceColorBuilder(
      imageSource: takes ? source : null,
      keepsLast: true,
      builder: (context, color) {
        final cover =
            color ??
            (takes && preview != null
                ? CoverPalette.peekSourceColor(preview)
                : null);
        // Gray until the cover is read: closer to any color than white is.
        final page = takes
            ? CodaTint.page(cover ?? Colors.grey, brightness)
            : null;
        final theme = page == null
            ? Theme.of(context)
            : _themeOf(context, page);
        return CodaTint(
          color: page,
          child: Theme(
            data: theme,
            child: HeaderPalette(
              scheme: theme.colorScheme,
              child: widget.child,
            ),
          ),
        );
      },
    );
  }
}

/// The cover itself behind the top of its page, blurred until only its colors
/// are left, and gone into the page's own color at the foot.
class CodaCoverMist extends ConsumerWidget {
  const CodaCoverMist({super.key, required this.source});

  final String? source;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = CodaTint.of(context);
    if (page == null) return const SizedBox.shrink();
    // A slow phone has the one color the blur would come to.
    final picture = ref.watch(lowEndDeviceProvider)
        ? null
        : coverImageProvider(source, cacheWidth: 64);
    if (picture == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              SettledBlur(
                sigma: 36,
                child: Image(
                  image: picture,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  // White stays legible on the brightest cover.
                  color: const Color(0xff8c8c8c),
                  colorBlendMode: BlendMode.modulate,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, 0.55, 1],
                    colors: [
                      page.withValues(alpha: 0.35),
                      page.withValues(alpha: 0.5),
                      page,
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
