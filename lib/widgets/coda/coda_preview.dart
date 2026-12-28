import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/widgets/coda/coda_bottom_bar.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';

/// A small page in the Coda style, for the setting that picks it: a title in
/// its bar, a song and the tabs, all in the chosen color.
class CodaPreview extends StatelessWidget {
  const CodaPreview({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final corners = BorderRadius.circular(Corners.card);
    return ExcludeSemantics(
      child: IgnorePointer(
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: corners,
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: corners,
            child: ColoredBox(
              color: scheme.brightness == Brightness.dark
                  ? Colors.black
                  : Colors.white,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CodaBarSurface(
                    line: VerticalDirection.down,
                    blur: false,
                    child: SizedBox(
                      height: CodaTheme.navBarHeight,
                      child: Center(
                        child: Text(
                          l10n.navLibrary,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(CodaTheme.pageInset),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          color: scheme.surfaceContainerHighest,
                          child: Icon(
                            CupertinoIcons.music_note_2,
                            size: 22,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            l10n.appName,
                            style: theme.textTheme.bodyLarge,
                          ),
                        ),
                        Icon(
                          CupertinoIcons.play_circle,
                          size: 28,
                          color: scheme.primary,
                        ),
                      ],
                    ),
                  ),
                  CodaBarSurface(
                    line: VerticalDirection.up,
                    blur: false,
                    child: CodaTabBar(
                      destinations: codaDestinations(context, const [
                        ShellTab.home,
                        ShellTab.browse,
                        ShellTab.radio,
                        ShellTab.library,
                        ShellTab.search,
                      ], (_) => 0),
                      selectedIndex: 3,
                      onSelected: (_) {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
