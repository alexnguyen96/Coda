import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/found_song.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/friend_listen.dart';
import 'package:mornye/providers/friend_listens_provider.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_refresh_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/track_collection_quick_actions.dart';

/// When somebody played a song, in words.
String friendListenTime(AppLocalizations l10n, FriendListen listen) {
  final now = DateTime.now();
  if (listen.isPlaying(now)) return l10n.friendsPlaying;
  final since = now.difference(listen.at);
  if (since.inHours < 1) return l10n.timeMinutesAgo(since.inMinutes);
  if (since.inDays < 1) return l10n.timeHoursAgo(since.inHours);
  if (since.inDays < 7) return l10n.dateDaysAgo(since.inDays);
  return DateFormat.yMMMd(
    l10n.localeName.replaceAll('_', '-'),
  ).format(listen.at.toLocal());
}

/// What the people the listener follows at a linked service played last.
class FriendsScreen extends ConsumerWidget {
  const FriendsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final friends =
        ref.watch(friendListensProvider.select((s) => s.value)) ??
        const <FriendListen>[];
    return Scaffold(
      body: AppRefreshIndicator(
        onRefresh: () => ref.refresh(friendListensProvider.future),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            AppSliverHeader.page(title: l10n.friends),
            AppRefreshIndicator.sliver(),
            SliverToBoxAdapter(
              child: friends.isEmpty
                  ? Padding(
                      padding: EdgeInsets.all(tokens.gapXl),
                      child: Text(
                        l10n.friendsNone,
                        textAlign: TextAlign.center,
                      ),
                    )
                  : SettingsGroup(
                      children: [
                        for (final (index, friend) in friends.indexed)
                          _FriendRow(
                            key: ValueKey(friend.id),
                            friend: friend,
                            last: index == friends.length - 1,
                          ),
                      ],
                    ),
            ),
            const NavBarSliverSpacer(),
          ],
        ),
      ),
    );
  }
}

class _FriendRow extends ConsumerWidget {
  const _FriendRow({super.key, required this.friend, required this.last});

  final FriendListen friend;
  final bool last;

  static const _size = 44.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final song = friend.song;
    return GestureDetector(
      onLongPress: () => TrackCollectionQuickActions.showTrackOptionsSheet(
        context,
        ref,
        song,
        held: true,
      ),
      child: SettingsItem(
        leading: SizedBox.square(
          dimension: _size,
          child: ClipOval(
            child: PlayerArtwork(
              artUri: friend.picture,
              colorScheme: Theme.of(context).colorScheme,
              cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context))
                  .ceil(),
              iconSize: 22,
            ),
          ),
        ),
        title: friend.name,
        subtitle: [
          [
            song.name,
            song.artistName,
          ].where((part) => part.isNotEmpty).join(' · '),
          [
            friendListenTime(l10n, friend),
            if (friend.from.isNotEmpty) friend.from,
          ].join(' · '),
        ].join('\n'),
        showChevron: false,
        showDivider: !last,
        onTap: () => unawaited(openFoundSong(context, ref, song)),
      ),
    );
  }
}
