import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/free_audiobooks_provider.dart';
import 'package:mornye/providers/podcast_provider.dart';
import 'package:mornye/screens/podcasts/podcast_list_screens.dart';
import 'package:mornye/services/audiobooks/free_audiobooks.dart';
import 'package:mornye/services/lyrics_translation_languages.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/album_detail_header.dart';
import 'package:mornye/widgets/app_search_field.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/header_toolbar_actions.dart';
import 'package:mornye/widgets/loaded_sliver_fade_in.dart' show fadeLoadedState;
import 'package:mornye/widgets/podcasts/podcast_common.dart';
import 'package:mornye/widgets/podcasts/podcast_shelves.dart';
import 'package:mornye/widgets/podcasts/podcast_show_tiles.dart';
import 'package:mornye/widgets/radio/radio_common.dart'
    show mediaSearchRowWidth;

/// The free audiobooks: the ones the listener follows, the most played ones
/// and a search. A book opens as the show its feed makes of it, where it
/// streams, downloads and goes on where it stopped.
class FreeAudiobooksScreen extends ConsumerStatefulWidget {
  const FreeAudiobooksScreen({super.key});

  @override
  ConsumerState<FreeAudiobooksScreen> createState() =>
      _FreeAudiobooksScreenState();
}

class _FreeAudiobooksScreenState extends ConsumerState<FreeAudiobooksScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';

  /// The book whose feed is being looked up.
  String? _opening;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    final term = value.trim();
    if (term.isEmpty) {
      setState(() => _query = '');
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _query = term);
    });
  }

  void _clearSearch() {
    _debounce?.cancel();
    _search.clear();
    setState(() => _query = '');
  }

  Future<void> _open(FreeAudiobook book) async {
    if (_opening != null) return;
    setState(() => _opening = book.id);
    try {
      final feed = await ref.read(freeAudiobooksProvider).feedOf(book);
      if (!mounted) return;
      if (feed == null) {
        showPodcastMessage(context, context.l10n.freeAudiobookNoFeed);
        return;
      }
      unawaited(openPodcastShow(context, feed, known: _row(book, feed)));
    } on PodcastDirectoryException catch (error) {
      if (mounted) {
        showPodcastMessage(context, podcastDirectoryErrorText(context, error));
      }
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  static PodcastSearchResult _row(FreeAudiobook book, String feedUrl) =>
      PodcastSearchResult(
        title: book.title,
        author: book.author,
        feedUrl: feedUrl,
        imageUrl: book.imageUrl,
        genre: book.length.isEmpty ? null : book.length,
      );

  String _languageName(BuildContext context, String code) => code.isEmpty
      ? context.l10n.freeAudiobookAllLanguages
      : lyricsTranslationLanguages
                .where((language) => language.code.split('-').first == code)
                .firstOrNull
                ?.nativeName ??
            code;

  Widget _languageButton(String chosen) => Builder(
    builder: (button) => HeaderCircleButton(
      icon: Icons.language,
      tooltip: context.l10n.freeAudiobookLanguage,
      onPressed: () => showHeaderMenu(
        button,
        choiceTitle: context.l10n.freeAudiobookLanguage,
        groups: [
          [
            for (final code in ['', ...freeAudiobookLanguages.keys])
              ContextMenuAction(
                icon: code.isEmpty ? Icons.public : Icons.language,
                label: _languageName(context, code),
                checked: code == chosen,
                onSelected: () => ref
                    .read(freeAudiobookLanguageProvider.notifier)
                    .choose(code),
              ),
          ],
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final language = ref.watch(freeAudiobookLanguageProvider);
    final request = (term: _query, language: language);
    final books = ref.watch(freeAudiobookListProvider(request));
    final found = books.value;
    final own = _query.isNotEmpty
        ? const <PodcastShowSummary>[]
        : [
            for (final summary in ref.watch(
              podcastsProvider.select((state) => state.shows),
            ))
              if (isFreeAudiobookFeed(summary.show.feedUrl)) summary,
          ];
    final inset = podcastPageInset(context);
    return Scaffold(
      body: CustomScrollView(
        keyboardDismissBehavior: searchedListKeyboard,
        slivers: [
          AppSliverHeader.page(
            title: l10n.freeAudiobooks,
            actions: [
              HeaderToolbarGroup(children: [_languageButton(language)]),
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.gapLg),
              child: mediaSearchRowWidth(
                context,
                AppSearchField(
                  controller: _search,
                  hintText: l10n.freeAudiobookSearchHint,
                  clearTooltip: l10n.podcastSearchClear,
                  onChanged: _onSearchChanged,
                  onSubmitted: _onSearchChanged,
                  onClear: _clearSearch,
                  samplesBackdrop: false,
                  compact: context.isMornye && isDesktopPlatform,
                ),
              ),
            ),
          ),
          if (own.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: PodcastSectionTitle(
                title: l10n.freeAudiobooksYours,
                inset: inset,
              ),
            ),
            PodcastShowGrid(
              inset: podcastShelfInset(context),
              itemCount: own.length,
              itemBuilder: (context, index) =>
                  podcastFollowedShowTile(context, own[index]),
            ),
          ],
          SliverToBoxAdapter(
            child: PodcastSectionTitle(
              title: _query.isEmpty
                  ? l10n.freeAudiobooksPopular
                  : l10n.freeAudiobooksFound,
              inset: inset,
            ),
          ),
          ...fadeLoadedState(
            context,
            loading: found == null && !books.hasError,
            key: ValueKey(('free-audiobooks', request)),
            [
              if (found != null && found.isEmpty)
                SliverToBoxAdapter(
                  child: PodcastEmptyNote(
                    icon: Icons.search_off,
                    title: _query.isEmpty
                        ? l10n.freeAudiobookNone
                        : l10n.freeAudiobookNotFound(_query),
                  ),
                )
              else if (found != null)
                podcastRowsSliver(
                  context,
                  count: found.length,
                  across: true,
                  itemKey: (index) => ValueKey(found[index].id),
                  itemBuilder: (context, index) {
                    final book = found[index];
                    return Opacity(
                      opacity: _opening == book.id ? 0.5 : 1,
                      child: PodcastShowRow(
                        result: _row(book, book.id),
                        onTap: () => unawaited(_open(book)),
                      ),
                    );
                  },
                )
              else if (books.hasError)
                SliverToBoxAdapter(
                  child: PodcastDirectoryErrorState(
                    error: books.error,
                    onRetry: () =>
                        ref.invalidate(freeAudiobookListProvider(request)),
                  ),
                )
              else
                podcastListSkeletonSliver(context, count: 8),
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, tokens.gapLg, inset, 0),
              child: Text(
                l10n.freeAudiobooksNote,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}
