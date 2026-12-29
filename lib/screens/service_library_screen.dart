import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_view_provider.dart';
import 'package:mornye/screens/service_section_screen.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_refresh_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/service_library_settings.dart';

/// What a person keeps at a music service: its playlists, albums and
/// artists, each in one line under a band that opens them all.
class ServiceLibraryScreen extends ConsumerWidget {
  const ServiceLibraryScreen({super.key, required this.service});

  final LibraryService service;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(serviceLibraryProvider(service));
    final problem = state.problem;
    final unread = state.library.unread;
    final theme = Theme.of(context);
    return Scaffold(
      body: AppRefreshIndicator(
        onRefresh: ref.read(serviceLibraryProvider(service).notifier).sync,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            AppSliverHeader.page(title: service.label),
            AppRefreshIndicator.sliver(),
            if (problem != null ||
                state.syncing ||
                state.library.isEmpty ||
                unread > 0)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      state.syncing
                          ? state.total == 0
                                ? l10n.serviceReading
                                : l10n.serviceReadingCount(
                                    state.done,
                                    state.total,
                                  )
                          : problem != null
                          ? serviceProblemText(
                              l10n,
                              service,
                              problem,
                              status: state.status,
                            )
                          : unread > 0
                          ? l10n.serviceUnread(unread)
                          : l10n.serviceLibraryEmpty,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            for (final section in ServiceSection.values)
              SliverToBoxAdapter(
                child: ServiceShelf(
                  service: service,
                  section: section,
                  title: serviceSectionTitle(l10n, section),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            const NavBarSliverSpacer(),
          ],
        ),
      ),
    );
  }
}
