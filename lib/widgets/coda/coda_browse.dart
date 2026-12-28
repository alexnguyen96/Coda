import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/repo_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/shell_navigation_service.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/widgets/nav_destination_icons.dart';

/// Opens the Store, a tab in the other styles, from Browse. It counts the
/// updates waiting there.
class CodaStoreButton extends ConsumerWidget {
  const CodaStoreButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(settingsProvider.select((s) => s.showExtensionStore))) {
      return const SizedBox.shrink();
    }
    return IconButton(
      key: const ValueKey('coda-open-store'),
      tooltip: context.l10n.storeTitle,
      icon: NavigationBadge(
        watchCount: (ref) =>
            ref.watch(repoProvider.select((s) => s.updatesAvailableCount)),
        child: const Icon(CupertinoIcons.square_grid_2x2, size: 23),
      ),
      onPressed: () => ShellNavigationService.requestTab(ShellTab.repository),
    );
  }
}

/// Browse before any extension gives it a feed.
class CodaBrowseEmpty extends StatelessWidget {
  const CodaBrowseEmpty({super.key, required this.onOpenExtensions});

  final VoidCallback onOpenExtensions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.l10n.browseEmptyTitle,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontSize: 22,
            fontWeight: FontWeight.w400,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          context.l10n.browseEmptySubtitle,
          textAlign: TextAlign.center,
          style: CodaTheme.caption(context).copyWith(fontSize: 14),
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed: onOpenExtensions,
          child: Text(context.l10n.searchGetExtensions),
        ),
      ],
    );
  }
}
