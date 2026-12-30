import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/hidden_songs_provider.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/cached_cover_image.dart';
import 'package:mornye/widgets/error_card.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/track_card.dart';

/// Every hidden song, each with a button that shows it again.
class HiddenSongsPage extends ConsumerWidget {
  const HiddenSongsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final songs = ref.watch(hiddenSongsProvider);
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          AppSliverHeader.page(title: l10n.hiddenSongs),
          if (songs.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.visibility_off_outlined,
                title: l10n.hiddenSongsEmpty,
                message: l10n.hiddenSongsDescription,
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: SettingsInfoCard(
                icon: Icons.info_outline,
                message: l10n.hiddenSongsDescription,
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              ),
            ),
            SliverList.builder(
              itemCount: songs.length,
              itemBuilder: (context, index) => TrackCardSegment.at(
                key: ValueKey(songs[index].key),
                index: index,
                count: songs.length,
                child: _HiddenSongRow(song: songs[index]),
              ),
            ),
          ],
          const NavBarSliverSpacer(),
        ],
      ),
    );
  }
}

class _HiddenSongRow extends ConsumerWidget {
  const _HiddenSongRow({required this.song});

  final HiddenSong song;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = context.tokens.coverCompact;
    final placeholder = TrackCoverPlaceholder(size: size);
    return TrackCard(
      style: collectionTrackCardStyle(context),
      leadingArtwork: true,
      leadingWidth: size,
      leading: ClipRRect(
        borderRadius: context.tokens.borderRadiusThumb,
        child: switch (song.cover) {
          null => placeholder,
          final cover => CachedCoverImage(
            imageUrl: cover,
            width: size,
            height: size,
            memCacheWidth: (size * 2).toInt(),
            placeholder: (_, _) => placeholder,
            errorWidget: (_, _, _) => placeholder,
          ),
        },
      ),
      title: song.title,
      subtitle: Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: AppIconButton(
        icon: const AppIcon.adaptive(Icons.visibility_outlined),
        tooltip: context.l10n.songShow,
        onPressed: () => ref.read(hiddenSongsProvider.notifier).show(song),
      ),
    );
  }
}
