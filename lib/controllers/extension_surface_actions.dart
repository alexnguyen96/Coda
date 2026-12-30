import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/catalog_playback.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/controllers/found_song.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/screens/extension_collection_screens.dart';
import 'package:mornye/screens/extension_page_screen.dart';
import 'package:mornye/screens/extension_sign_in_screen.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/extension_web_view.dart';

final _log = AppLogger('ExtensionSurfaces');

/// Opens a page of an extension, or plays its song.
Future<void> openExtensionItem(
  BuildContext context,
  WidgetRef ref,
  Track item,
) async {
  if (!item.isCollection) return openFoundSong(context, ref, item);
  final extensionId = item.source ?? '';
  pushViaPreferredNavigator(
    context,
    (_) => item.isArtistItem
        ? ExtensionArtistScreen(
            extensionId: extensionId,
            artistId: item.id,
            artistName: item.name,
            coverUrl: item.coverUrl,
          )
        : item.isPlaylistItem
        ? ExtensionPlaylistScreen(
            extensionId: extensionId,
            playlistId: item.id,
            playlistName: item.name,
            coverUrl: item.coverUrl,
          )
        : ExtensionAlbumScreen(
            extensionId: extensionId,
            albumId: item.id,
            albumName: item.name,
            coverUrl: item.coverUrl,
          ),
  );
}

/// Does what a tap on a block of [extension] asks for. True when the place it
/// is on has new blocks to show, so that a sheet should stay.
Future<bool> tapExtensionBlock(
  BuildContext context,
  WidgetRef ref, {
  required Extension extension,
  required BlockTarget target,
  required ExtensionSurface surface,
  required String about,
}) async {
  switch (target) {
    case OpensItem(:final item):
      await openExtensionItem(context, ref, item);
      return false;
    case RunsAction(:final name):
      final ExtensionReply reply;
      try {
        reply = ExtensionReply.parse(
          await ref.read(askExtensionProvider)(extension.id, 'tap', [
            name,
            surface.name,
            jsonDecode(about),
          ]),
          extensionId: extension.id,
        );
      } catch (error) {
        _log.w('${extension.id} failed after a tap: $error');
        if (context.mounted) {
          showAppSnackBar(
            context,
            content: Text(
              '${extension.displayName}: ${context.friendlyError(error)}',
            ),
          );
        }
        return true;
      }
      if (context.mounted) {
        await applyExtensionReply(context, ref, extension, reply);
      }
      return reply.refresh.contains(surface);
  }
}

/// Does what an extension answered. It cannot ask to sign in again right after
/// a sign-in, which would hold the listener there.
Future<void> applyExtensionReply(
  BuildContext context,
  WidgetRef ref,
  Extension extension,
  ExtensionReply reply, {
  bool maySignIn = true,
}) async {
  if (reply.message.isNotEmpty) {
    showAppSnackBar(
      context,
      content: Text('${extension.displayName}: ${reply.message}'),
    );
  }
  for (final surface in reply.refresh) {
    ref.read(surfaceRevisionProvider((extension.id, surface)).notifier).bump();
  }
  if (reply.post case final data?) {
    ref.read(extensionPagePostsProvider).add((
      extensionId: extension.id,
      data: data,
    ));
  }
  final player = ref.read(musicPlayerControllerProvider);
  // The last to be put next plays first.
  for (final (songs, next) in [
    (reply.playNext, true),
    (reply.addToQueue, false),
  ]) {
    if (songs.isEmpty) continue;
    await player.enqueueMedia(
      await catalogQueueMedia(ref, songs),
      playNext: next,
    );
  }
  await runExtensionPlayerCommand(
    player,
    reply,
    playing: ref.read(playbackPlayingProvider),
  );
  if (!context.mounted) return;
  if (reply.signIn case final signIn?
      when maySignIn && extension.signsInOnWebsites) {
    await _signIn(context, ref, extension, signIn);
  } else if (reply.open case final item?) {
    await openExtensionItem(context, ref, item);
  } else if (reply.opensPage &&
      extension.hasPage &&
      ref.read(extensionWebViewProvider) != null) {
    openExtensionPage(context, extension);
  }
}

/// Shows the website and tells the extension how it ended.
Future<void> _signIn(
  BuildContext context,
  WidgetRef ref,
  Extension extension,
  WebSignIn signIn,
) async {
  final result = ref.read(extensionWebViewProvider) == null
      ? const {'error': 'unavailable'}
      : await Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<Map<String, String>>(
                fullscreenDialog: true,
                builder: (_) =>
                    ExtensionSignInScreen(extension: extension, signIn: signIn),
              ),
            ) ??
            const {'error': 'closed'};
  if (!context.mounted) return;
  try {
    final reply = ExtensionReply.parse(
      await ref.read(askExtensionProvider)(extension.id, 'signIn', [result]),
      extensionId: extension.id,
    );
    if (!context.mounted) return;
    await applyExtensionReply(context, ref, extension, reply, maySignIn: false);
  } catch (error) {
    _log.w('${extension.id} failed after a sign-in: $error');
    if (context.mounted) {
      showAppSnackBar(
        context,
        content: Text(
          '${extension.displayName}: ${context.friendlyError(error)}',
        ),
      );
    }
  }
}

/// Whether [extension] has a page this device can show.
bool offersExtensionPage(WidgetRef ref, Extension extension) =>
    extension.enabled &&
    extension.hasPage &&
    ref.watch(extensionWebViewProvider) != null;

/// Opens the page [extension] brings along.
void openExtensionPage(BuildContext context, Extension extension) =>
    pushViaPreferredNavigator(
      context,
      (_) => ExtensionPageScreen(extension: extension),
    );

Future<void> runExtensionPlayerCommand(
  MusicPlayerController player,
  ExtensionReply reply, {
  required bool playing,
}) async {
  switch (reply.player) {
    case ExtensionPlayerCommand.play when !playing:
      await player.togglePlayPause(false);
    case ExtensionPlayerCommand.pause when playing:
      await player.togglePlayPause(true);
    case ExtensionPlayerCommand.next:
      await player.next();
    case ExtensionPlayerCommand.previous:
      await player.previous();
    case ExtensionPlayerCommand.seek:
      await player.seek(reply.position);
    case _:
  }
}
