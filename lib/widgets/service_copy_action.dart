import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/service_library_settings.dart';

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
