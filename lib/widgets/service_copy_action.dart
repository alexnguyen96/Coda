import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/playlist_picker_sheet.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:mornye/widgets/spotify_blend_sheet.dart';
import 'package:mornye/widgets/spotify_scan_sheet.dart';

/// Makes the playlist [name] at each service the person is signed in at,
/// other than the one it follows.
List<ContextMenuAction> serviceCopyActions(
  BuildContext context,
  WidgetRef ref, {
  required String playlistId,
  required String name,
  required List<Track> tracks,
}) => [
  for (final service in LibraryService.values)
    if (!playlistId.startsWith(service.localPlaylistId('')) &&
        ref.read(serviceLibraryProvider(service)).connected)
      ContextMenuAction(
        icon: Icons.playlist_add,
        label: context.l10n.serviceCopyPlaylist(service.label),
        onSelected: () =>
            unawaited(_copy(context, ref, service, name: name, tracks: tracks)),
      ),
];

Future<void> _copy(
  BuildContext context,
  WidgetRef ref,
  LibraryService service, {
  required String name,
  required List<Track> tracks,
}) async {
  final l10n = context.l10n;
  final account = ref.read(serviceLibraryProvider(service).notifier);
  void say(String text) {
    if (!context.mounted) return;
    showAppSnackBar(context, content: Text(text));
  }

  say(l10n.serviceCopying(service.label));
  try {
    final missing = await account.copyPlaylist(name, tracks);
    say(
      missing.isEmpty
          ? l10n.serviceCopied(service.label)
          : missing.length == tracks.length
          ? l10n.serviceCopiedNone(service.label)
          : l10n.serviceCopiedSome(missing.length, service.label),
    );
  } on ServiceException catch (error) {
    say(serviceProblemText(l10n, service, error.problem));
  }
}

/// What can be done at its service with the playlist that the Library's own
/// playlist [playlistId] follows: rename or delete it where that is the
/// person's and the service allows it, or see who else is in it.
List<ContextMenuAction> servicePlaylistActions(
  BuildContext context,
  WidgetRef ref,
  String playlistId,
) {
  final service = LibraryService.ofPlaylist(playlistId);
  if (service == null) return const [];
  final account = ref.read(serviceLibraryProvider(service));
  final row = account.library.playlists
      .where((row) => service.localPlaylistId(row.id) == playlistId)
      .firstOrNull;
  if (!account.connected || row == null) return const [];
  final l10n = context.l10n;
  final edits = service.editsPlaylists && row.editable;
  final root = Navigator.of(context, rootNavigator: true).context;
  return [
    if (row.blend)
      ContextMenuAction(
        icon: Icons.group_outlined,
        label: l10n.blendMenu,
        kind: MenuKind.asks,
        onSelected: () =>
            unawaited(showBlendMembers(root, playlist: row.id, name: row.name)),
      ),
    if (service == LibraryService.spotify)
      ?spotifyScanAction(
        context,
        address: 'spotify:playlist:${row.id}',
        name: row.name,
      ),
    if (edits || row.blend)
      ContextMenuAction(
        icon: Icons.drive_file_rename_outline,
        label: l10n.servicePlaylistRename(service.label),
        kind: MenuKind.asks,
        onSelected: () async {
          final name = await promptPlaylistName(
            context,
            title: l10n.servicePlaylistRename(service.label),
            confirmLabel: l10n.dialogSave,
            initialName: row.name,
          );
          final next = name?.trim() ?? '';
          if (next.isEmpty || next == row.name || !context.mounted) return;
          await _edit(
            context,
            ref,
            service,
            row.id,
            (client) => row.blend && client is SpotifyLibraryClient
                ? client.blends.rename(row.id, next)
                : client.editor.renamePlaylist(row.id, next),
            done: l10n.collectionPlaylistRenamed,
          );
        },
      ),
    if (edits)
      ContextMenuAction(
        icon: Icons.delete_outline,
        label: l10n.servicePlaylistDelete(service.label),
        kind: MenuKind.asks,
        destructive: true,
        onSelected: () async {
          final sure = await showAppConfirmDialog(
            context,
            title: l10n.servicePlaylistDeleteTitle(row.name, service.label),
            message: l10n.servicePlaylistDeleteMessage(service.label),
            confirmLabel: l10n.dialogDelete,
            destructive: true,
            errorConfirm: true,
          );
          if (!sure || !context.mounted) return;
          await _edit(
            context,
            ref,
            service,
            row.id,
            (client) => client.editor.deletePlaylist(row.id),
            done: l10n.servicePlaylistDeleted(service.label),
          );
        },
      ),
  ];
}

Future<void> _edit(
  BuildContext context,
  WidgetRef ref,
  LibraryService service,
  String playlist,
  Future<void> Function(ServiceClient client) change, {
  required String done,
}) async {
  final l10n = context.l10n;
  final account = ref.read(serviceLibraryProvider(service).notifier);
  String said;
  try {
    await account.talk(change);
    unawaited(account.reread(playlist));
    said = done;
  } on ServiceException catch (error) {
    said = serviceProblemText(l10n, service, error.problem);
  }
  if (context.mounted) showAppSnackBar(context, content: Text(said));
}
