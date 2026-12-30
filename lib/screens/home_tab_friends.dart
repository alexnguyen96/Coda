part of 'home_tab.dart';

/// The song each friend played last, in the shelves of the Mornye and Coda
/// Home.
class _HomeFriendsShelf extends StatelessWidget {
  const _HomeFriendsShelf({required this.friends, required this.inset});

  final List<FriendListen> friends;
  final double inset;

  @override
  Widget build(BuildContext context) => _HomeShelfSize(
    inset: inset,
    builder: (context, coverSize) => _HomeShelf(
      inset: inset,
      coverSize: coverSize,
      captionLines: 2,
      itemCount: friends.length,
      itemBuilder: (context, index) => Consumer(
        builder: (context, ref, _) {
          final friend = friends[index];
          final song = friend.song;
          void showOptions({Offset? position, bool held = false}) =>
              TrackCollectionQuickActions.showTrackOptionsSheet(
                context,
                ref,
                song,
                position: position,
                held: held,
              );
          return DesktopContextMenuRegion(
            onContextMenu: (position) => showOptions(position: position),
            child: _HomeShelfTile(
              size: coverSize,
              title: friend.name,
              subtitle: _friendSong(friend),
              semanticLabel: '${friend.name}, ${_friendSong(friend)}',
              cover: _FriendCover(friend: friend, size: coverSize),
              onLongPress: () => showOptions(held: true),
              onTap: () => unawaited(openFoundSong(context, ref, song)),
            ),
          );
        },
      ),
    ),
  );
}

String _friendSong(FriendListen friend) => [
  friend.song.name,
  friend.song.artistName,
].where((part) => part.isNotEmpty).join(' · ');

/// The cover of the song with the picture of who played it in its corner.
class _FriendCover extends StatelessWidget {
  const _FriendCover({required this.friend, required this.size});

  final FriendListen friend;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final face = size * 0.3;
    return Stack(
      fit: StackFit.expand,
      children: [
        PlayerArtwork(
          artUri: friend.song.coverUrl,
          colorScheme: scheme,
          cacheWidth: _homeCacheWidth(context, size),
          iconSize: size / 4,
        ),
        if (friend.picture != null)
          PositionedDirectional(
            end: 6,
            bottom: 6,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: scheme.surface, width: 2),
              ),
              child: ClipOval(
                child: SizedBox.square(
                  dimension: face,
                  child: PlayerArtwork(
                    artUri: friend.picture,
                    colorScheme: scheme,
                    cacheWidth: _homeCacheWidth(context, face),
                    iconSize: face / 2,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// [friend] on the covers of the Material Home.
_HomeCover _homeFriendCover(
  BuildContext context,
  WidgetRef ref,
  FriendListen friend,
) => _HomeCover(
  id: friend.id,
  title: friend.name,
  subtitle: _friendSong(friend),
  label: '${friend.name}, ${_friendSong(friend)}',
  art: (context, size) => _FriendCover(friend: friend, size: size),
  onTap: () => unawaited(openFoundSong(context, ref, friend.song)),
  onMenu: (tile, position) async {
    TrackCollectionQuickActions.showTrackOptionsSheet(
      tile,
      ref,
      friend.song,
      position: position,
    );
  },
);
