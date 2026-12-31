import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/service_song_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/utils/spotify_address.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/library_view_toggle.dart';
import 'package:mornye/widgets/playlist_picker_sheet.dart';
import 'package:mornye/widgets/service_library_settings.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/spotify_scan_sheet.dart';

/// Whether a song menu has a row for the person's services.
bool serviceSongOffered(WidgetRef ref) =>
    ref.read(linkedServicesProvider).isNotEmpty;

String serviceSongLabel(BuildContext context, WidgetRef ref) =>
    switch (ref.read(linkedServicesProvider)) {
      [final service] => context.l10n.serviceSong(service.label),
      _ => context.l10n.serviceSongAll,
    };

/// The row of a song menu that opens [showServiceSong]; null while the
/// person is signed in at no service.
ContextMenuAction? serviceSongMenuAction(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  VoidCallback? onDone,
}) {
  if (!serviceSongOffered(ref)) return null;
  final root = Navigator.of(context, rootNavigator: true).context;
  return ContextMenuAction(
    icon: Icons.library_add_outlined,
    label: serviceSongLabel(context, ref),
    kind: MenuKind.asks,
    onSelected: () {
      onDone?.call();
      unawaited(showServiceSong(root, track));
    },
  );
}

/// Lets the person like [track] at their services and sort it into their
/// playlists there.
Future<void> showServiceSong(BuildContext context, Track track) =>
    showAppScrollableBottomSheet<void>(
      context: context,
      title: context.l10n.serviceSongAll,
      subtitle: [
        track.name.trim(),
        track.artistName.trim(),
      ].where((part) => part.isNotEmpty).join(' · '),
      builder: (_, controller) =>
          _ServiceSongPage(track: track, controller: controller),
    );

class _ServiceSongPage extends ConsumerStatefulWidget {
  const _ServiceSongPage({required this.track, required this.controller});

  final Track track;
  final ScrollController controller;

  @override
  ConsumerState<_ServiceSongPage> createState() => _ServiceSongPageState();
}

class _ServiceSongPageState extends ConsumerState<_ServiceSongPage> {
  /// Null until the person picks one, for the first.
  LibraryService? _picked;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final services = ref.watch(linkedServicesProvider);
    final own = LibraryService.of(widget.track.id);
    final service =
        services.where((service) => service == _picked).firstOrNull ??
        // The song's own service has it for certain.
        services
            .where(
              (service) =>
                  service == own || service.scheme == widget.track.source,
            )
            .firstOrNull ??
        services.firstOrNull;
    return ListView(
      controller: widget.controller,
      padding: EdgeInsets.only(bottom: tokens.gapXl),
      children: [
        if (services.length > 1)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.gapLg,
              vertical: tokens.gapSm,
            ),
            child: LibraryViewToggle(
              labels: [for (final service in services) service.label],
              selected: services.indexOf(service!),
              onChanged: (index) => setState(() => _picked = services[index]),
            ),
          ),
        if (service != null)
          _AtService(
            key: ValueKey(service),
            service: service,
            track: widget.track,
          ),
      ],
    );
  }
}

/// The song at one service.
class _AtService extends ConsumerStatefulWidget {
  const _AtService({super.key, required this.service, required this.track});

  final LibraryService service;
  final Track track;

  @override
  ConsumerState<_AtService> createState() => _AtServiceState();
}

class _AtServiceState extends ConsumerState<_AtService> {
  late final _song = serviceSongProvider((
    service: widget.service,
    track: widget.track,
  ));

  /// Why the service did not do the last thing it was asked for.
  ServiceProblem? _problem;
  bool _making = false;

  Future<void> _tell(Future<ServiceProblem?> change) async {
    setState(() => _problem = null);
    final problem = await change;
    if (mounted && problem != null) setState(() => _problem = problem);
  }

  Future<void> _make() async {
    final l10n = context.l10n;
    final name = await promptPlaylistName(
      context,
      title: l10n.collectionCreatePlaylist,
      confirmLabel: l10n.actionCreate,
      textInputAction: TextInputAction.done,
      isDefault: true,
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    setState(() => _making = true);
    await _tell(ref.read(_song.notifier).keepInNew(name.trim()));
    if (mounted) setState(() => _making = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final service = widget.service;
    final song = ref.watch(_song);
    if (song.isLoading) {
      return Padding(
        padding: EdgeInsets.all(context.tokens.gapXl),
        child: const Center(child: AppLoadingIndicator()),
      );
    }
    if (song.hasError) {
      final error = song.error;
      return Column(
        children: [
          _Note(
            serviceProblemText(
              l10n,
              service,
              error is ServiceException
                  ? error.problem
                  : ServiceProblem.unexpected,
            ),
          ),
          TextButton(
            onPressed: () => ref.invalidate(_song),
            child: Text(l10n.dialogRetry),
          ),
        ],
      );
    }
    final found = song.value;
    if (found == null) return _Note(l10n.serviceSongNone(service.label));
    final notifier = ref.read(_song.notifier);

    SettingsItem rating(
      SongRating rating,
      String title,
      IconData icon, {
      bool last = false,
    }) {
      final on = found.rating == rating;
      return SettingsItem.choice(
        icon: icon,
        title: title,
        selected: on,
        showDivider: !last,
        onTap: () => _tell(notifier.rate(on ? SongRating.none : rating)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_problem case final problem?)
          _Note(serviceProblemText(l10n, service, problem)),
        SettingsGroup(
          children: [
            rating(
              SongRating.liked,
              l10n.serviceSongLike,
              Icons.favorite_border,
              last: !service.dislikes,
            ),
            if (service.dislikes)
              rating(
                SongRating.disliked,
                l10n.serviceSongDislike,
                Icons.thumb_down_outlined,
                last: true,
              ),
          ],
        ),
        SettingsSectionHeader(title: l10n.libraryCopyPlaylists),
        SettingsGroup(
          children: [
            SettingsItem(
              icon: Icons.add,
              title: l10n.collectionCreatePlaylist,
              busy: _making,
              showChevron: false,
              showDivider: found.places.isNotEmpty,
              onTap: _making ? null : _make,
            ),
            for (final (index, place) in found.places.indexed)
              SettingsItem.choice(
                title: place.name,
                selected: place.holds,
                showDivider: index < found.places.length - 1,
                onTap: place.holds && !service.editsPlaylists
                    ? null
                    : () =>
                          _tell(notifier.keepIn(place.id, holds: !place.holds)),
              ),
          ],
        ),
        if (!service.editsPlaylists)
          _Note(l10n.serviceSongOnlyAdds(service.label)),
        if (spotifyUriIn(found.id) case final uri?) ...[
          const SizedBox(height: 12),
          SettingsGroup(
            children: [
              SettingsItem(
                icon: Icons.qr_code_scanner,
                title: l10n.spotifyScan,
                showDivider: false,
                onTap: () => unawaited(
                  showSpotifyScan(context, uri: uri, name: widget.track.name),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.tokens.gapXl,
        vertical: context.tokens.gapMd,
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
