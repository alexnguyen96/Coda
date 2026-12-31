import 'dart:async';

import 'package:audio_service/audio_service.dart' show AudioServiceRepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/catalog_playback.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';

/// Plays [track] by itself, and then songs like it without an end.
Future<void> playSongStation(
  BuildContext context,
  WidgetRef ref,
  Track track,
) async {
  // Autoplay finds what follows, and leaves a queue alone that repeats.
  ref.read(settingsProvider.notifier).setAutoplay(true);
  final player = ref.read(musicPlayerControllerProvider);
  await player.setRepeatMode(AudioServiceRepeatMode.none);
  if (!context.mounted) return;
  await playCatalogSong(context, ref, track);
}

/// The row of a song menu that starts [playSongStation].
ContextMenuAction songStationMenuAction(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  VoidCallback? onDone,
}) {
  final root = Navigator.of(context, rootNavigator: true).context;
  return ContextMenuAction(
    icon: Icons.sensors,
    label: context.l10n.songStation,
    onSelected: () {
      onDone?.call();
      unawaited(playSongStation(root, ref, track));
    },
  );
}
