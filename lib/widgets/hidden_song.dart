import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/hidden_songs_provider.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';

/// [cover] when it is an address another device can open too; a file of this
/// one may be gone tomorrow.
String? _address(String? cover) {
  final address = cover?.trim() ?? '';
  return address.startsWith('http') ? address : null;
}

HiddenSong songToHide({
  required String title,
  required String artist,
  String? cover,
}) => HiddenSong(title: title, artist: artist, cover: _address(cover));

/// The song playing as [item].
HiddenSong playingSongToHide(MediaItem item) => songToHide(
  title: item.title,
  artist: item.artist ?? '',
  cover: item.artUri?.toString(),
);

bool isSongHidden(WidgetRef ref, HiddenSong song) =>
    ref.read(songHiddenProvider((title: song.title, artist: song.artist)));

/// Hides [song], with a message that can take it back, or shows it again.
/// [root] outlives the menu that asked.
Future<void> toggleSongHidden(
  BuildContext root,
  WidgetRef ref,
  HiddenSong song,
) async {
  final songs = ref.read(hiddenSongsProvider.notifier);
  if (isSongHidden(ref, song)) {
    await songs.show(song);
    if (!root.mounted) return;
    showAppSnackBar(root, content: Text(root.l10n.songShownAgain(song.title)));
    return;
  }
  unawaited(songs.hide(song));
  showAppSnackBar(
    root,
    content: Text(root.l10n.songHidden(song.title)),
    duration: const Duration(seconds: 6),
    action: SnackBarAction(
      label: root.l10n.queueUndo,
      onPressed: () => songs.show(song),
    ),
  );
}

/// The row of a song menu that hides [song] or shows it again.
ContextMenuAction hideSongMenuAction(
  BuildContext context,
  WidgetRef ref,
  HiddenSong song, {
  VoidCallback? onDone,
}) {
  final root = Navigator.of(context, rootNavigator: true).context;
  final hidden = isSongHidden(ref, song);
  return ContextMenuAction(
    icon: hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    label: hidden ? context.l10n.songShow : context.l10n.songHide,
    onSelected: () {
      onDone?.call();
      unawaited(toggleSongHidden(root, ref, song));
    },
  );
}

/// A song's row, pale while the song is hidden.
class HiddenSongFade extends ConsumerWidget {
  const HiddenSongFade({
    super.key,
    required this.title,
    required this.artist,
    required this.child,
  });

  final String title;
  final String artist;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(
      songHiddenProvider((title: title, artist: artist)),
    );
    return Semantics(
      hint: hidden ? context.l10n.songHiddenHint : null,
      child: Opacity(opacity: hidden ? 0.45 : 1, child: child),
    );
  }
}
