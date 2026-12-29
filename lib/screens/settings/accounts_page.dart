import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart' show pushPage;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/lastfm_home_provider.dart';
import 'package:mornye/screens/service_library_screen.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/lastfm_settings.dart';
import 'package:mornye/widgets/scrobble_settings.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:mornye/widgets/settings_group.dart';

/// The music services a person brings along: ListenBrainz or Last.fm for Home,
/// and the libraries they keep elsewhere.
class AccountsPage extends ConsumerWidget {
  const AccountsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.accountsTitle),
          const SliverToBoxAdapter(
            child: SettingsSectionHeader(title: 'ListenBrainz'),
          ),
          SliverToBoxAdapter(
            child: ListenBrainzSettings(
              service: ref.watch(listenBrainzServiceProvider),
              description: l10n.accountsListenBrainz,
            ),
          ),
          const SliverToBoxAdapter(
            child: SettingsSectionHeader(title: 'Last.fm'),
          ),
          SliverToBoxAdapter(
            child: LastfmSettings(service: ref.watch(lastfmServiceProvider)),
          ),
          for (final service in LibraryService.values) ...[
            SliverToBoxAdapter(
              child: SettingsSectionHeader(title: service.label),
            ),
            SliverToBoxAdapter(
              child: ServiceLibrarySettings(
                service: service,
                onOpen: () => unawaited(
                  pushPage<void>(
                    context,
                    (_) => ServiceLibraryScreen(service: service),
                  ),
                ),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
