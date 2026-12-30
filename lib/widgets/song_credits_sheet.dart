import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/widgets/extension_blocks.dart';
import 'package:mornye/providers/song_credits_provider.dart';
import 'package:mornye/services/playback_metadata.dart';
import 'package:mornye/services/song_credits.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:url_launcher/url_launcher.dart';

CreditedSong creditedTrack(Track track) => (
  title: track.name.trim(),
  artist: track.artistName.trim(),
  isrc: track.isrc?.trim() ?? '',
  seconds: track.duration,
  composer: track.composer?.trim() ?? '',
);

/// The song playing as [item]; [tags] are what its file says.
CreditedSong playingSongToCredit(MediaItem item, {Map<String, dynamic>? tags}) {
  final known = {...playbackAudioMetadataFromMediaItem(item), ...?tags};
  return (
    title: item.title.trim(),
    artist: item.artist?.trim() ?? '',
    isrc: known['isrc']?.toString().trim() ?? '',
    seconds: item.duration?.inSeconds ?? 0,
    composer: known['composer']?.toString().trim() ?? '',
  );
}

/// Shows who sang, played, wrote and produced [song]. A name opens the
/// artist from [context], which outlives the sheet.
Future<void> showSongCredits(BuildContext context, CreditedSong song) =>
    showAppScrollableBottomSheet<void>(
      context: context,
      title: context.l10n.songCredits,
      subtitle: [
        song.title,
        song.artist,
      ].where((part) => part.isNotEmpty).join(' · '),
      builder: (sheet, controller) => _SongCreditsList(
        song: song,
        controller: controller,
        onOpen: (name) {
          Navigator.of(sheet).pop();
          if (!context.mounted) return;
          unawaited(navigateToArtist(context, artistName: name));
        },
      ),
    );

/// The row of a song menu that opens [showSongCredits].
ContextMenuAction songCreditsMenuAction(
  BuildContext context,
  CreditedSong song, {
  VoidCallback? onDone,
}) {
  final root = Navigator.of(context, rootNavigator: true).context;
  return ContextMenuAction(
    icon: Icons.groups_outlined,
    label: context.l10n.songCredits,
    kind: MenuKind.asks,
    onSelected: () {
      onDone?.call();
      unawaited(showSongCredits(root, song));
    },
  );
}

class _SongCreditsList extends ConsumerWidget {
  const _SongCreditsList({
    required this.song,
    required this.controller,
    required this.onOpen,
  });

  final CreditedSong song;
  final ScrollController controller;
  final ValueChanged<String> onOpen;

  static String _heading(AppLocalizations l10n, CreditGroup group) =>
      switch (group) {
        CreditGroup.performed => l10n.songCreditsPerformed,
        CreditGroup.written => l10n.songCreditsWritten,
        CreditGroup.produced => l10n.songCreditsProduced,
        CreditGroup.sound => l10n.songCreditsSound,
      };

  static String _capital(String text) =>
      text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final found = ref.watch(songCreditsProvider(song));
    final credits = found.value;
    return ListView(
      controller: controller,
      padding: EdgeInsets.only(bottom: tokens.gapXl),
      children: [
        if (found.isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.gapXl),
            child: const Center(child: AppLoadingIndicator()),
          )
        else if (credits == null) ...[
          _Note(l10n.songCreditsFailed),
          Center(
            child: TextButton(
              onPressed: () => ref.invalidate(songCreditsProvider(song)),
              child: Text(l10n.dialogRetry),
            ),
          ),
        ] else ...[
          for (final MapEntry(key: group, value: people)
              in credits.groups.entries) ...[
            SettingsSectionHeader(title: _heading(l10n, group)),
            SettingsGroup(
              children: [
                for (final (index, person) in people.indexed)
                  SettingsItem(
                    title: person.name,
                    subtitle: person.roles.isEmpty
                        ? null
                        : _capital(person.roles.join(', ')),
                    showDivider: index < people.length - 1,
                    onTap: () => onOpen(person.name),
                  ),
              ],
            ),
          ],
          if (credits.isEmpty) _Note(l10n.songCreditsNone),
          _Note(
            credits.sources.isEmpty
                ? l10n.songCreditsFrom
                : l10n.songCreditsFromMore(credits.sources.join(', ')),
          ),
          if (credits.page case final page?)
            Center(
              child: TextButton(
                onPressed: () => unawaited(
                  launchUrl(page, mode: LaunchMode.externalApplication),
                ),
                child: Text(l10n.songCreditsOpen),
              ),
            ),
        ],
        ExtensionBlocks(
          surface: ExtensionSurface.song,
          about: extensionSubject(
            kind: 'track',
            name: song.title,
            artists: song.artist,
            isrc: song.isrc,
            seconds: song.seconds,
          ),
        ),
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
