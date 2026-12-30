import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/saved_album.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/providers/saved_albums_provider.dart';
import 'package:mornye/screens/service_library_entries.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/coda/coda_action_row.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';

/// The person's online albums, without those that show in the shelf of a
/// linked service.
List<SavedAlbum> _watchAlbums(BuildContext context, WidgetRef ref) {
  final albums = ref.watch(savedAlbumsProvider);
  // Only the headers of this design have such shelves.
  final repeated = codaHeaders(context)
      ? ref.watch(repeatedRowsProvider.select((repeated) => repeated.saved))
      : const <String>{};
  return repeated.isEmpty
      ? albums
      : [
          for (final album in albums)
            if (!repeated.contains(album.key)) album,
        ];
}

/// The albums found online that are in the Library, in a line of covers over
/// those with files. Takes no room while there are none.
class SavedAlbumsShelf extends ConsumerWidget {
  const SavedAlbumsShelf({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = _watchAlbums(context, ref);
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
    final albums = _watchAlbums(context, ref);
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
