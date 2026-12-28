import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/mini_player.dart';
import 'package:mornye/widgets/nav_destination_icons.dart';

/// The name of the Store's page, which is no tab in Coda.
const storePageRoute = '/store';

/// Coda's tabs, in [tabs] order, with [watchQueued] counting the downloads
/// on Library.
List<NavigationDestination> codaDestinations(
  BuildContext context,
  List<ShellTab> tabs,
  int Function(WidgetRef) watchQueued,
) {
  final l10n = context.l10n;
  return [
    for (final tab in tabs)
      switch (tab) {
        ShellTab.home => NavigationDestination(
          icon: const Icon(CupertinoIcons.house),
          selectedIcon: const Icon(CupertinoIcons.house_fill),
          label: l10n.navHome,
        ),
        ShellTab.browse => NavigationDestination(
          icon: const Icon(CupertinoIcons.star),
          selectedIcon: const Icon(CupertinoIcons.star_fill),
          label: l10n.navBrowse,
        ),
        ShellTab.radio => NavigationDestination(
          icon: const Icon(CupertinoIcons.dot_radiowaves_left_right),
          label: l10n.navRadio,
        ),
        ShellTab.library => NavigationDestination(
          icon: NavigationBadge(
            watchCount: watchQueued,
            child: const Icon(CupertinoIcons.music_note_2),
          ),
          label: l10n.navLibrary,
        ),
        ShellTab.search => NavigationDestination(
          icon: const Icon(CupertinoIcons.search),
          label: l10n.mornyeSearch,
        ),
        ShellTab.repository => NavigationDestination(
          icon: const Icon(CupertinoIcons.square_grid_2x2),
          label: l10n.navStore,
        ),
        ShellTab.settings => NavigationDestination(
          icon: const Icon(CupertinoIcons.gear_alt),
          label: l10n.navSettings,
        ),
      },
  ];
}

/// The foot of Coda's pages: the small player docked on the tab bar, both on
/// one translucent ground from side to side. The keyboard covers it.
class CodaBottomBar extends StatelessWidget {
  const CodaBottomBar({super.key, required this.tabs, required this.blur});

  /// Null beside a navigation rail, where only the small player stands.
  final Widget? tabs;
  final bool blur;

  @override
  Widget build(BuildContext context) => Visibility(
    visible: MediaQuery.viewInsetsOf(context).bottom <= 0,
    maintainState: true,
    child: CodaBarSurface(
      line: VerticalDirection.up,
      blur: blur,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MiniPlayer(bottomPadding: 0),
            if (tabs case final tabs?)
              Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: tabs,
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
