import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/library_twins_provider.dart';
import 'package:mornye/utils/adaptive_layout.dart';
import 'package:mornye/widgets/library_view_toggle.dart';

/// Chooses which service's version shows of the playlists that more than one
/// service has. Takes no room while there are none.
class PlaylistSourceSwitch extends ConsumerWidget {
  const PlaylistSourceSwitch({super.key}) : playlistId = null, onSwitch = null;

  /// On the page of one playlist, for it alone: [onSwitch] gets the id of the
  /// version to show in place of [playlistId].
  const PlaylistSourceSwitch.of(
    String this.playlistId, {
    super.key,
    required ValueChanged<String> this.onSwitch,
  });

  final String? playlistId;
  final ValueChanged<String>? onSwitch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(playlistTwinsProvider);
    final id = playlistId;
    final twins = id == null
        ? null
        : all.where((twins) => twins.containsValue(id)).firstOrNull;
    if (all.isEmpty || id != null && twins == null) {
      return const SizedBox.shrink();
    }
    final services = [
      for (final service in LibraryService.preferred)
        if (twins?.containsKey(service) ??
            all.any((twins) => twins.containsKey(service)))
          service,
    ];
    final chosen =
        ref.watch(playlistSourceProvider.select((s) => s.service)) ??
        services.first;
    final selected = services.indexWhere(
      (service) => twins == null ? service == chosen : twins[service] == id,
    );
    final sources = ref.read(playlistSourceProvider.notifier);
    final inset = 16 + wideListInset(context);
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(inset, 8, inset, 4),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          label: context.l10n.playlistSource,
          container: true,
          explicitChildNodes: true,
          child: LibraryViewToggle(
            labels: [for (final service in services) service.label],
            selected: selected < 0 ? 0 : selected,
            onChanged: (index) {
              final service = services[index];
              if (twins == null) {
                unawaited(sources.useEverywhere(service));
                return;
              }
              final next = twins[service]!;
              if (next == id) return;
              unawaited(sources.pick(next, twins));
              onSwitch!(next);
            },
          ),
        ),
      ),
    );
  }
}
