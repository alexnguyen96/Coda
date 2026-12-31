import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_view_provider.dart';
import 'package:mornye/screens/service_library_entries.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/coda/coda_action_sheet.dart';
import 'package:mornye/widgets/coda/coda_chrome.dart';
import 'package:mornye/widgets/coda/coda_shelf.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/header_toolbar_actions.dart';
import 'package:mornye/widgets/mornye_context_menu.dart';

String serviceSectionTitle(AppLocalizations l10n, ServiceSection section) =>
    switch (section) {
      ServiceSection.playlists => l10n.searchPlaylists,
      ServiceSection.albums => l10n.searchAlbums,
      ServiceSection.artists => l10n.searchArtists,
    };

/// The lines under a cover.
int _captionLines(ServiceSection section) =>
    section == ServiceSection.artists ? 1 : 2;

typedef _Rows = ({
  int count,

  /// Whether the service told when any of them was added.
  bool dated,

  /// The one at an index, as a cover of a side or else as a line.
  Widget Function(int index, {double? side}) entry,
});

/// [library] without the albums and artists called [ids].
ServiceLibrary _without(ServiceLibrary library, Set<String> ids) => ids.isEmpty
    ? library
    : library.copyWith(
        albums: [
          for (final album in library.albums)
            if (!ids.contains(album.id)) album,
        ],
        artists: [
          for (final artist in library.artists)
            if (!ids.contains(artist.id)) artist,
        ],
      );

/// What a [section] leaves out, as another service has it.
Set<String> _watchRepeated(WidgetRef ref, ServiceSection section) => ref.watch(
  repeatedRowsProvider.select(
    (repeated) => switch (section) {
      // Those are playlists of the Library, which leaves them out itself.
      ServiceSection.playlists => const {},
      ServiceSection.albums => repeated.albums,
      ServiceSection.artists => repeated.artists,
    },
  ),
);

_Rows _rowsOf(
  LibraryService service,
  ServiceSection section,
  ServiceLibrary library,
  ServiceSort sort,
) {
  switch (section) {
    case ServiceSection.playlists:
      final rows = sortServicePlaylists(library.playlists, sort);
      return (
        count: rows.length,
        dated: rows.any((row) => row.added != null),
        entry: (index, {side}) => ServicePlaylistEntry(
          key: ValueKey(rows[index].id),
          service: service,
          playlist: rows[index],
          side: side,
          last: index == rows.length - 1,
        ),
      );
    case ServiceSection.albums:
      final rows = sortServiceAlbums(library.albums, sort);
      return (
        count: rows.length,
        dated: rows.any((row) => row.added != null),
        entry: (index, {side}) => ServiceAlbumEntry(
          key: ValueKey(rows[index].id),
          album: rows[index],
          side: side,
          last: index == rows.length - 1,
        ),
      );
    case ServiceSection.artists:
      final rows = sortServiceArtists(library.artists, sort);
      return (
        count: rows.length,
        dated: rows.any((row) => row.added != null),
        entry: (index, {side}) => ServiceArtistEntry(
          key: ValueKey(rows[index].id),
          artist: rows[index],
          side: side,
          last: index == rows.length - 1,
        ),
      );
  }
}

/// One section of a service in a line of covers under a band that opens it
/// whole. Takes no room while there is nothing in it.
class ServiceShelf extends ConsumerWidget {
  const ServiceShelf({
    super.key,
    required this.service,
    required this.section,
    this.title,
    this.distinct = false,
  });

  final LibraryService service;
  final ServiceSection section;

  /// Null to name the service.
  final String? title;

  /// Whether what another service has as well shows with that one alone.
  final bool distinct;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = _without(
      ref.watch(serviceLibraryProvider(service).select((s) => s.library)),
      distinct ? _watchRepeated(ref, section) : const {},
    );
    // Read here already, so the page opens in the view it was left in.
    ref.listen(serviceViewProvider((service, section)), (_, _) {});
    final rows = _rowsOf(service, section, library, ServiceSort.own);
    if (rows.count == 0) return const SizedBox.shrink();
    return Column(
      children: [
        CodaSectionBand(
          title: title ?? context.l10n.serviceFrom(service.label),
          onOpen: () => unawaited(
            pushPage<void>(
              context,
              (_) => ServiceSectionScreen(
                service: service,
                section: section,
                distinct: distinct,
              ),
            ),
          ),
        ),
        CodaCoverShelf(
          itemCount: rows.count,
          itemBuilder: (context, index, side) => rows.entry(index, side: side),
          rows: 1,
          captionLines: _captionLines(section),
        ),
      ],
    );
  }
}

/// Every playlist, album or artist of a service, in lines or as covers and in
/// the order chosen from the button in the bar.
class ServiceSectionScreen extends ConsumerStatefulWidget {
  const ServiceSectionScreen({
    super.key,
    required this.service,
    required this.section,
    this.distinct = false,
  });

  final LibraryService service;
  final ServiceSection section;

  /// Whether what another service has as well shows with that one alone.
  final bool distinct;

  @override
  ConsumerState<ServiceSectionScreen> createState() =>
      _ServiceSectionScreenState();
}

class _ServiceSectionScreenState extends ConsumerState<ServiceSectionScreen> {
  final _scroll = ScrollController();

  /// There can be thousands, so they are sorted once for each change.
  _Rows? _rows;
  (ServiceLibrary, ServiceSort, Set<String>)? _rowsFor;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _choose({bool? grid, ServiceSort? sort}) {
    unawaited(
      ref
          .read(serviceViewProvider((widget.service, widget.section)).notifier)
          .set(grid: grid, sort: sort),
    );
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  (String, IconData) _about(ServiceSort sort, bool dated) {
    final l10n = context.l10n;
    final named = widget.section == ServiceSection.artists;
    return switch (sort) {
      ServiceSort.own => (
        dated
            ? l10n.libraryRecentlyAdded
            : l10n.serviceSortOwn(widget.service.label),
        Icons.schedule,
      ),
      ServiceSort.nameAsc => (
        named ? l10n.serviceSortNameAZ : l10n.searchSortTitleAZ,
        Icons.sort_by_alpha,
      ),
      ServiceSort.nameDesc => (
        named ? l10n.serviceSortNameZA : l10n.searchSortTitleZA,
        Icons.sort_by_alpha,
      ),
      ServiceSort.artist => (l10n.searchSortArtistAZ, Icons.person_outline),
      ServiceSort.newest => (
        l10n.libraryFilterSortYearDesc,
        Icons.event_outlined,
      ),
      ServiceSort.oldest => (
        l10n.libraryFilterSortYearAsc,
        Icons.event_outlined,
      ),
      ServiceSort.mostSongs => (l10n.serviceSortMostSongs, Icons.music_note),
    };
  }

  void _openMenu(BuildContext button, ServiceView view, {required bool dated}) {
    final l10n = context.l10n;
    final layouts = [
      (l10n.appearanceHistoryViewList, Icons.view_list),
      (l10n.appearanceHistoryViewGrid, Icons.grid_view),
    ];
    final orders = [
      for (final sort in widget.section.sorts) (sort, _about(sort, dated)),
    ];
    if (context.isCoda && !isDesktopPlatform) {
      unawaited(_openSheet(button, view, layouts, orders));
      return;
    }
    unawaited(
      showHeaderMenu(
        button,
        groups: [
          [
            for (final (index, (label, icon)) in layouts.indexed)
              ContextMenuAction(
                icon: icon,
                label: label,
                checked: view.grid == (index == 1),
                onSelected: () => _choose(grid: index == 1),
              ),
          ],
          [
            for (final (sort, (label, icon)) in orders)
              ContextMenuAction(
                icon: icon,
                label: label,
                checked: sort == view.sort,
                onSelected: () => _choose(sort: sort),
              ),
          ],
        ],
      ),
    );
  }

  /// The menu as a sheet: one switch between lines and covers over the
  /// orders, so that the two choices do not read as one list.
  Future<void> _openSheet(
    BuildContext button,
    ServiceView view,
    List<(String, IconData)> layouts,
    List<(ServiceSort, (String, IconData))> orders,
  ) async {
    final choice = await showCodaActionSheet<({bool? grid, ServiceSort? sort})>(
      context: button,
      headerApart: true,
      header: Builder(
        builder: (sheet) => CodaSegmentedControl(
          labels: [for (final (label, _) in layouts) label],
          icons: [for (final (_, icon) in layouts) icon],
          selectedIndex: view.grid ? 1 : 0,
          onChanged: (index) =>
              Navigator.pop(sheet, (grid: index == 1, sort: null)),
        ),
      ),
      builder: (sheet) => MornyeContextMenu(
        groups: [
          [
            for (final (sort, (label, icon)) in orders)
              MornyeMenuAction(
                icon: icon,
                label: label,
                selected: sort == view.sort,
                onPressed: () => Navigator.pop(sheet, (grid: null, sort: sort)),
              ),
          ],
        ],
      ),
    );
    if (choice == null || !mounted) return;
    _choose(grid: choice.grid, sort: choice.sort);
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final library = ref.watch(
      serviceLibraryProvider(widget.service).select((s) => s.library),
    );
    final view = ref.watch(serviceViewProvider((widget.service, section)));
    final repeated = widget.distinct
        ? _watchRepeated(ref, section)
        : const <String>{};
    if (_rowsFor != (library, view.sort, repeated)) {
      _rowsFor = (library, view.sort, repeated);
      _rows = _rowsOf(
        widget.service,
        section,
        _without(library, repeated),
        view.sort,
      );
    }
    final rows = _rows!;
    final elsewhere =
        switch (section) {
          ServiceSection.playlists => library.playlists.length,
          ServiceSection.albums => library.albums.length,
          ServiceSection.artists => library.artists.length,
        } -
        rows.count;
    final theme = Theme.of(context);
    return Scaffold(
      body: CustomScrollView(
        controller: _scroll,
        slivers: [
          AppSliverHeader.page(
            title: serviceSectionTitle(context.l10n, section),
            actions: [
              Builder(
                builder: (button) => IconButton(
                  tooltip: context.l10n.serviceViewAndSort,
                  icon: const Icon(Icons.sort),
                  onPressed: () => _openMenu(button, view, dated: rows.dated),
                ),
              ),
            ],
          ),
          if (elsewhere > 0)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  codaCoverGap,
                  8,
                  codaCoverGap,
                  view.grid ? 12 : 8,
                ),
                child: Text(
                  context.l10n.serviceAlsoElsewhere(
                    elsewhere,
                    [
                      for (final other in LibraryService.preferred.takeWhile(
                        (other) => other != widget.service,
                      ))
                        if (ref.watch(
                          serviceLibraryProvider(
                            other,
                          ).select((state) => state.connected),
                        ))
                          other.label,
                    ].join(', '),
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          if (view.grid)
            SliverLayoutBuilder(
              builder: (context, constraints) {
                final measure = CodaCoverMeasure.of(
                  constraints.crossAxisExtent,
                );
                return SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: measure.columns,
                    crossAxisSpacing: codaCoverGap,
                    mainAxisExtent: CodaCoverMeasure.extent(
                      context,
                      measure.side,
                      lines: _captionLines(section),
                    ),
                  ),
                  itemCount: rows.count,
                  itemBuilder: (context, index) =>
                      rows.entry(index, side: measure.side),
                );
              },
            )
          else
            SliverFixedExtentList.builder(
              itemExtent: CodaListRow.heightOf(context),
              itemCount: rows.count,
              itemBuilder: (context, index) => rows.entry(index),
            ),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
