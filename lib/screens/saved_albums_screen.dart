import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/screens/service_library_entries.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

/// The albums found online that are in the Library, in a line of covers over
/// those with files. Takes no room while there are none.
class SavedAlbumsShelf extends ConsumerWidget {
  const SavedAlbumsShelf({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(savedAlbumsProvider);
    if (albums.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        CodaSectionBand(
          title: context.l10n.librarySavedAlbums,
          onOpen: () => unawaited(
            pushPage<void>(context, (_) => const SavedAlbumsScreen()),
          ),
        ),
        CodaCoverShelf(
          itemCount: albums.length,
          itemBuilder: (context, index, side) => SavedAlbumEntry(
            key: ValueKey(albums[index].key),
            album: albums[index],
            side: side,
          ),
          rows: 1,
          captionLines: 2,
        ),
      ],
    );
  }
}

/// All of them.
class SavedAlbumsScreen extends ConsumerWidget {
  const SavedAlbumsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(savedAlbumsProvider);
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: context.l10n.librarySavedAlbums),
          SliverLayoutBuilder(
            builder: (context, constraints) {
              final measure = CodaCoverMeasure.of(constraints.crossAxisExtent);
              return SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: measure.columns,
                  crossAxisSpacing: codaCoverGap,
                  mainAxisExtent: CodaCoverMeasure.extent(
                    context,
                    measure.side,
                  ),
                ),
                itemCount: albums.length,
                itemBuilder: (context, index) => SavedAlbumEntry(
                  key: ValueKey(albums[index].key),
                  album: albums[index],
                  side: measure.side,
                ),
              );
            },
          ),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
