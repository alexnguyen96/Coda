// ignore_for_file: invalid_use_of_protected_member
part of 'home_tab.dart';

/// What Coda's Search shows before anything is typed: the words searched for
/// before, then what was opened from here. Both can be cleared at once, or
/// line by line with a swipe.
extension _CodaSearch on _HomeTabState {
  /// The bar over Search: the field with Cancel beside it while it is in use,
  /// and where to look under it. It stays as the results scroll.
  Widget _buildCodaSearchHeader() => Builder(
    builder: (context) {
      final l10n = context.l10n;
      final scheme = Theme.of(context).colorScheme;
      final field = CodaSearchField.heightOf(context);
      return SliverAppBar(
        pinned: true,
        automaticallyImplyLeading: false,
        toolbarHeight: field + 16,
        titleSpacing: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: statusIconsOver(scheme.surface),
        flexibleSpace: const CodaBarSurface(
          line: VerticalDirection.down,
          child: SizedBox.expand(),
        ),
        title: ListenableBuilder(
          listenable: Listenable.merge([_searchFocusNode, _urlController]),
          builder: (context, _) {
            final inUse =
                _searchFocusNode.hasFocus || _urlController.text.isNotEmpty;
            return Row(
              children: [
                // The empty strip around the field is part of its tap.
                Expanded(
                  child: FieldReach(
                    child: Container(
                      height: field + 16,
                      alignment: Alignment.center,
                      padding: const EdgeInsetsDirectional.only(
                        start: CodaTheme.pageInset,
                      ),
                      child: _buildSearchBar(),
                    ),
                  ),
                ),
                if (inUse)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minimumSize: const Size(44, 44),
                      foregroundColor: scheme.primary,
                      textStyle: Theme.of(context).textTheme.bodyLarge
                          ?.copyWith(fontSize: 16, letterSpacing: -0.2),
                    ),
                    onPressed: _cancelCodaSearch,
                    child: Text(l10n.dialogCancel),
                  )
                else
                  _buildCodaSearchMenu(),
              ],
            );
          },
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(46),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              CodaTheme.pageInset,
              0,
              CodaTheme.pageInset,
              4,
            ),
            child: CodaSegmentedControl(
              key: const ValueKey('search-scope'),
              labels: [l10n.searchScopeAll, l10n.searchScopeMine],
              selectedIndex: _searchesLibrary ? 1 : 0,
              onChanged: (index) => _setSearchScope(library: index == 1),
            ),
          ),
        ),
      );
    },
  );

  void _cancelCodaSearch() {
    _searchFocusNode.unfocus();
    if (_urlController.text.isNotEmpty) _clearAndRefresh();
    ref.read(trackProvider.notifier).setShowingRecentAccess(false);
  }

  /// What else a search can start from, behind three dots.
  Widget _buildCodaSearchMenu() => Builder(
    builder: (context) => IconButton(
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      color: Theme.of(context).colorScheme.primary,
      icon: const Icon(CupertinoIcons.ellipsis, size: 22),
      onPressed: () => showMornyeContextMenu<void>(
        context: context,
        builder: (menu) => MornyeContextMenu(
          groups: [
            [
              MornyeMenuAction(
                icon: CupertinoIcons.doc_on_clipboard,
                label: context.l10n.actionPaste,
                onPressed: () {
                  Navigator.pop(menu);
                  _pasteFromClipboard();
                },
              ),
              MornyeMenuAction(
                icon: CupertinoIcons.square_arrow_down,
                label: context.l10n.homeImportCsvTooltip,
                onPressed: _isCsvImporting
                    ? null
                    : () {
                        Navigator.pop(menu);
                        _importCsv(this.context, ref);
                      },
              ),
            ],
          ],
        ),
      ),
    ),
  );

  /// One line that says why nothing online can be searched, over what was
  /// searched for before.
  Widget _buildCodaNoProvider() => SliverToBoxAdapter(
    child: Builder(
      builder: (context) => CodaPress(
        onTap: () => _getExtensions(context, ref),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            CodaTheme.pageInset,
            14,
            CodaTheme.pageInset,
            14,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.homeEmptyTitle,
                      style: Theme.of(
                        context,
                      ).textTheme.bodyLarge?.copyWith(fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.l10n.homeEmptySubtitle,
                      style: CodaTheme.caption(context).copyWith(fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                context.l10n.searchGetExtensions,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 15,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// Shows every result of one kind, from its first.
  void _openCodaResults(String filter) {
    if (_homeScrollController.hasClients) _homeScrollController.jumpTo(0);
    _selectSearchFilter(filter);
  }

  /// A result as a line of the page: its cover, two lines and three dots.
  Widget _codaResults(
    String title,
    int count,
    Widget Function(int index, bool showDivider) itemBuilder, {
    required VoidCallback? onOpen,
    required bool sort,
  }) => SliverMainAxisGroup(
    slivers: [
      SliverToBoxAdapter(
        child: Builder(
          builder: (context) => CodaPlainHeading(
            title: title,
            onOpen: onOpen,
            trailing: sort
                ? Row(
                    children: _buildSearchResultTools(
                      Theme.of(context).colorScheme,
                      showSortButton: true,
                    ),
                  )
                : null,
          ),
        ),
      ),
      SliverList.builder(
        itemCount: count,
        itemBuilder: (context, index) => Padding(
          padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
          child: itemBuilder(index, true),
        ),
      ),
    ],
  );

  Widget _codaClear(VoidCallback onPressed) => Builder(
    builder: (context) => TextButton(
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size(44, 44),
        foregroundColor: Theme.of(context).colorScheme.primary,
      ),
      onPressed: onPressed,
      child: Text(context.l10n.dialogClear),
    ),
  );

  Widget _codaSwipe({
    required String id,
    required VoidCallback onRemove,
    required Widget child,
  }) => Builder(
    builder: (context) => Dismissible(
      key: ValueKey(id),
      direction: DismissDirection.endToStart,
      background: ColoredBox(
        color: Theme.of(context).colorScheme.error,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              context.l10n.dialogRemove,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: 16,
                color: Theme.of(context).colorScheme.onError,
              ),
            ),
          ),
        ),
      ),
      onDismissed: (_) => onRemove(),
      // The red of the swipe stays behind the line.
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: CodaTheme.pageInset),
          child: child,
        ),
      ),
    ),
  );

  Future<void> _confirmClearTerms() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppAlertDialog(
        title: Text(dialogContext.l10n.searchRecentSearches),
        content: Text(dialogContext.l10n.searchClearSearchesMessage),
        actions: [
          AppDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.l10n.dialogCancel),
          ),
          AppDialogAction(
            filled: true,
            isDestructive: true,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.l10n.dialogClear),
          ),
        ],
      ),
    );
    if (confirmed == true) ref.read(searchTermsProvider.notifier).clear();
  }

  void _searchAgain(String term) {
    _urlController.text = term;
    _urlController.selection = TextSelection.collapsed(offset: term.length);
    _onSearchSubmitted();
  }

  Widget _buildCodaSearchTerms() => Consumer(
    builder: (context, ref, _) {
      final terms = ref.watch(searchTermsProvider);
      if (terms.isEmpty) return const SliverToBoxAdapter();
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: CodaSectionBand(
              title: context.l10n.searchRecentSearches,
              trailing: _codaClear(_confirmClearTerms),
            ),
          ),
          SliverList.builder(
            itemCount: terms.length,
            itemBuilder: (context, index) => _codaSwipe(
              id: 'term-${terms[index]}',
              onRemove: () =>
                  ref.read(searchTermsProvider.notifier).remove(terms[index]),
              child: CodaTextRow(
                key: ValueKey('search-term-$index'),
                icon: CupertinoIcons.search,
                text: terms[index],
                last: index == terms.length - 1,
                onTap: () => _searchAgain(terms[index]),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _buildCodaRecentAccess(
    _RecentAccessView view,
    ColorScheme colorScheme,
  ) {
    final items = view.uniqueItems;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: CodaSectionBand(
            title: context.l10n.searchRecentlyOpened,
            trailing: items.isEmpty
                ? null
                : _codaClear(_confirmClearRecentAccess),
          ),
        ),
        if (items.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                children: [
                  Text(
                    context.l10n.recentEmpty,
                    textAlign: TextAlign.center,
                    style: CodaTheme.caption(context).copyWith(fontSize: 14),
                  ),
                  if (view.hasHiddenDownloads)
                    TextButton(
                      onPressed: () => ref
                          .read(recentAccessProvider.notifier)
                          .clearHiddenDownloads(),
                      child: Text(context.l10n.recentShowAllDownloads),
                    ),
                ],
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final file = view.downloadFilePathByRecentKey[item.recentKey];
              final (icon, label) = _recentAccessType(item);
              return _codaSwipe(
                id: 'recent-${item.recentKey}',
                onRemove: () => _removeRecentAccessItem(item),
                child: CodaListRow(
                  title: item.name,
                  subtitle: _recentAccessSubtitle(item, label),
                  explicit: item.explicit,
                  round: item.type == RecentAccessType.artist,
                  last: index == items.length - 1,
                  cover: DownloadableCover(
                    coverUrl: item.imageUrl,
                    baseName: item.subtitle == null
                        ? item.name
                        : '${item.subtitle} - ${item.name}',
                    child: _DownloadedOrRemoteCover(
                      downloadedFilePath: item.providerId == 'download'
                          ? file
                          : null,
                      imageUrl: item.imageUrl,
                      width: 44,
                      height: 44,
                      borderRadius: BorderRadius.zero,
                      fallbackIcon: icon,
                      colorScheme: colorScheme,
                    ),
                  ),
                  onTap: () => _navigateToRecentItem(item, filePath: file),
                ),
              );
            },
          ),
      ],
    );
  }
}
