import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:mornye/providers/coda_cover_color_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/routes/now_playing_route.dart';
import 'package:mornye/theme/coda_cover_wash.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/theme/status_icons.dart';
import 'package:mornye/utils/desktop_platform.dart';

/// The cover's colors for what Coda draws from the song that plays.
CodaWash watchCodaWash(BuildContext context, WidgetRef ref) {
  final scheme = Theme.of(context).colorScheme;
  if (context.isPaper) return CodaWash.plain(scheme);
  final color = ref.watch(codaCoverColorProvider);
  return color == null
      ? CodaWash.plain(scheme)
      : CodaWash.of(color, scheme.brightness);
}

/// Moves [builder] from one cover's colors to the next one's.
class CodaWashBuilder extends ConsumerWidget {
  const CodaWashBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, CodaWash wash) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TweenAnimationBuilder(
    tween: CodaWashTween(end: watchCodaWash(context, ref)),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 400),
    curve: Curves.easeOut,
    builder: (context, wash, _) => builder(context, wash),
  );
}

/// Whether the status bar and the small player hold the cover's colors while
/// the player is closed.
bool watchKeepsPlayerColor(WidgetRef ref) =>
    ref.watch(themeProvider.select((theme) => theme.keepPlayerColor)) &&
    ref.watch(currentMediaItemProvider.select((item) => item.value != null));

/// Lays the cover's color under the status bar, over whatever page is up.
///
/// Coda's player ends below the status bar, and this is what stands above
/// it: it comes in as the player rises and leaves with it, or stays for good
/// with Keep Player Color. The clock and the battery turn with it.
class CodaStatusStrip extends ConsumerWidget {
  const CodaStatusStrip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final height = MediaQuery.paddingOf(context).top;
    final shown =
        !isDesktopPlatform && context.isCoda && !context.isPaper && height > 0;
    // The page keeps its place in the tree whether or not the strip shows.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (shown)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: height,
            child: _Strip(
              keeps:
                  watchKeepsPlayerColor(ref) &&
                  ref.watch(
                    settingsProvider.select((s) => s.usesBuiltInPlayer),
                  ),
            ),
          ),
      ],
    );
  }
}

class _Strip extends StatelessWidget {
  const _Strip({required this.keeps});

  final bool keeps;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<double>(
      valueListenable: NowPlayingRoute.openProgress,
      builder: (context, open, _) {
        final opacity = keeps ? 1.0 : open;
        if (opacity <= 0) return const SizedBox.expand();
        return CodaWashBuilder(
          builder: (context, wash) {
            final fill = ColoredBox(
              key: const ValueKey('coda-status-strip'),
              color: wash.fill.withValues(alpha: opacity),
              child: const SizedBox.expand(),
            );
            return opacity < 0.5
                ? fill
                : AnnotatedRegion<SystemUiOverlayStyle>(
                    value: statusIconsOver(wash.fill),
                    child: fill,
                  );
          },
        );
      },
    ),
  );
}
