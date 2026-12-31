import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/widgets/online_song_button.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/song_length.dart';
import 'package:mornye/widgets/track_collection_quick_actions.dart';

/// A song another service tells of, in a list. Holding it opens its menu.
class OnlineSongRow extends ConsumerWidget {
  const OnlineSongRow({
    super.key,
    required this.song,
    required this.showDivider,
    required this.onTap,
    this.queue,
    this.queueIndex = 0,
  });

  final Track song;
  final bool showDivider;
  final VoidCallback onTap;

  /// The list [song] is in, at [queueIndex]: it then has the button for what
  /// a tap does not do.
  final List<Track>? queue;
  final int queueIndex;

  static const _side = 44.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) => GestureDetector(
    onLongPress: () => TrackCollectionQuickActions.showTrackOptionsSheet(
      context,
      ref,
      song,
      held: true,
    ),
    child: SettingsItem(
      leading: ClipRRect(
        borderRadius: Corners.circular(8),
        child: SizedBox.square(
          dimension: _side,
          child: PlayerArtwork(
            artUri: song.coverUrl,
            colorScheme: Theme.of(context).colorScheme,
            cacheWidth: (_side * MediaQuery.devicePixelRatioOf(context))
                .round(),
            iconSize: _side / 2,
          ),
        ),
      ),
      title: song.name,
      subtitle: song.artistName.isEmpty ? null : song.artistName,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (queue != null) ...[
            OnlineSongButton(track: song, queue: queue, queueIndex: queueIndex),
            SizedBox(width: context.tokens.gapSm),
          ],
          SongLength.seconds(song.duration),
        ],
      ),
      showDivider: showDivider,
      showChevron: false,
      onTap: onTap,
    ),
  );
}
