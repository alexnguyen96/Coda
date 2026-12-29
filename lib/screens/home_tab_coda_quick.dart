part of 'home_tab.dart';

/// A Coda tile's width on a phone: a little under three to a page, so that
/// the next one shows that there are more.
const _codaQuickWidth = 124.0;

/// The same on a tablet.
const _codaQuickWideWidth = 148.0;

/// Quick play in Coda: one line of small tiles from edge to edge that goes
/// on under a swipe. The song on air shows a pause sign, and a tap on it
/// pauses.
class _HomeCodaQuickRow extends ConsumerWidget {
  const _HomeCodaQuickRow({required this.songs, required this.expected});

  /// Null while they are read.
  final List<UnifiedLibraryItem>? songs;

  /// How many songs the row holds a place for until then.
  final int expected;

  /// As in "Alternative · 2014", of what the file says.
  static String _detail(UnifiedLibraryItem song) {
    final genre = song.historyItem?.genre ?? song.localItem?.genre;
    final date = song.historyItem?.releaseDate ?? song.localItem?.releaseDate;
    final year = RegExp(r'\d{4}').firstMatch(date ?? '')?.group(0);
    return [?splitGenreTag(genre).firstOrNull, ?year].join(' · ');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final songs = this.songs;
    if (songs == null && expected == 0) return const SizedBox.shrink();
    final wide = MediaQuery.sizeOf(context).shortestSide >= 600;
    final width = wide ? _codaQuickWideWidth : _codaQuickWidth;
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: CodaToneTile.extentOf(context, width),
      child: songs == null
          ? null
          : ListView.builder(
              key: const ValueKey('home-quick-play-row'),
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: songs.length,
              itemExtent: width,
              itemBuilder: (context, index) {
                final song = songs[index];
                return Consumer(
                  key: ValueKey('home-quick-play-${song.id}'),
                  builder: (context, ref, _) {
                    final playback = ref.watch(
                      mediaItemPlaybackUiProvider((
                        id: song.id,
                        path: song.filePath,
                      )),
                    );
                    return CodaToneTile(
                      width: width,
                      cover: _homeLibraryCover(
                        song,
                        colorScheme,
                        width,
                        (width * MediaQuery.devicePixelRatioOf(context))
                            .round(),
                      ),
                      coverSource: _homeCoverSource(song),
                      title: song.trackName,
                      artist: song.artistName,
                      detail: _detail(song),
                      explicit:
                          song.historyItem?.explicit ??
                          song.localItem?.explicit ??
                          false,
                      playing: playback.isCurrent && playback.isPlaying,
                      label: context.l10n.a11yOpenTrackByArtist(
                        song.trackName,
                        song.artistName,
                      ),
                      onTap: playback.isCurrent
                          ? () => ref
                                .read(musicPlayerControllerProvider)
                                .togglePlayPause(playback.isPlaying)
                          : () => _homePlayLibraryItems(
                              context,
                              ref,
                              songs,
                              index,
                            ),
                    );
                  },
                );
              },
            ),
    );
  }
}
