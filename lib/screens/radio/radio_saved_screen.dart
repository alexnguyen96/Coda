import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/radio_provider.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/error_card.dart';
import 'package:mornye/widgets/radio/radio_common.dart';
import 'package:mornye/widgets/radio/radio_station_tile.dart';
import 'package:mornye/widgets/radio/station_sign.dart';

/// The listener's stations as a list, then the ones played lately: what the
/// starred list on the dial opens.
class RadioSavedScreen extends ConsumerWidget {
  const RadioSavedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final (favorites, recents) = ref.watch(
      radioProvider.select((state) => (state.favorites, state.recents)),
    );
    Widget rows(List<RadioStation> stations, {bool inRecents = false}) =>
        MediaRowColumns(
          inset: radioPageInset(context),
          count: stations.length,
          itemKey: (index) => ValueKey((inRecents, stations[index].id)),
          itemBuilder: (context, index) => RadioStationTile(
            station: stations[index],
            among: stations,
            inRecents: inRecents,
          ),
        );
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.radioYourStations),
          if (favorites.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: EmptyState(
                  icon: Icons.star_border,
                  title: l10n.radioYourStations,
                  message: keepStationHint(l10n),
                ),
              ),
            )
          else
            rows(favorites),
          if (recents.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: MediaSectionHeading(title: l10n.radioRecentlyPlayed),
            ),
            rows(recents, inRecents: true),
          ],
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
