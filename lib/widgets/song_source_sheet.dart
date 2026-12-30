import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/providers/song_source_provider.dart';
import 'package:mornye/services/streaming/song_account.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/utils/stream_source.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';

/// Why a source did not have the song, in a few words.
String streamAttemptReason(AppLocalizations l10n, SongStreamAttempt attempt) =>
    switch (attempt.failure) {
      SongStreamFailure.notFound => l10n.streamReasonNotFound,
      SongStreamFailure.verification ||
      SongStreamFailure.signIn => l10n.streamReasonAccount,
      SongStreamFailure.rateLimited => l10n.streamReasonBusy,
      _ => l10n.streamReasonFailed,
    };

/// The name of the extension or account called [id], or the id once it is
/// gone.
String streamProviderName(
  Iterable<Extension> extensions,
  Iterable<SongAccount> accounts,
  String id,
) =>
    extensions
        .where((extension) => extension.id == id)
        .firstOrNull
        ?.displayName ??
    accounts.where((account) => account.id == id).firstOrNull?.name ??
    id;

/// The stream [item] plays from now, or null for a song with a file.
SongStreamInfo? playingStream(MediaItem item) =>
    isStreamSource(item.extras?['source']?.toString())
    ? SongStreamInfo.from(item.extras)
    : null;

/// Whether another source could stream the song that plays.
bool canChangeSongSource(WidgetRef ref) =>
    ref.read(songAccountsProvider).length +
        ref.read(extensionProvider).streamProviders().length >
    1;

/// Chooses the source [item] streams from, for this song alone, and plays
/// it from there where it stands.
Future<void> showSongSourceSheet(
  BuildContext context,
  WidgetRef ref,
  MediaItem item,
) async {
  final l10n = context.l10n;
  final song = item.extras?['source']?.toString() ?? '';
  final info = playingStream(item);
  final sources = [
    for (final account in ref.read(songAccountsProvider))
      (Icons.person_outline, account.id, account.name),
    for (final extension in ref.read(extensionProvider).streamProviders())
      (Icons.extension_outlined, extension.id, extension.displayName),
  ];
  final chosen = await ref.read(songSourcesProvider.notifier).chosenFor(song);
  if (!context.mounted) return;
  final attempts = {
    for (final attempt in info?.attempts ?? const <SongStreamAttempt>[])
      attempt.provider: streamAttemptReason(l10n, attempt),
  };
  await showAppChoiceSheet<String?>(
    context: context,
    title: l10n.songSource,
    subtitle: item.title,
    selected: sources.any((source) => source.$2 == chosen) ? chosen : null,
    choices: [
      AppChoice(
        null,
        Icons.auto_awesome_outlined,
        l10n.songSourceAutomatic,
        subtitle: l10n.songSourceAutomaticDescription,
      ),
      for (final (icon, id, name) in sources)
        AppChoice(
          id,
          icon,
          name,
          subtitle: id == info?.provider
              ? l10n.songSourcePlaying
              : attempts[id],
        ),
    ],
    onSelected: (provider) => unawaited(_use(ref, song, provider, info)),
  );
}

Future<void> _use(
  WidgetRef ref,
  String song,
  String? provider,
  SongStreamInfo? playing,
) async {
  final controller = ref.read(musicPlayerControllerProvider);
  await ref.read(songSourcesProvider.notifier).choose(song, provider);
  // The usual order can lead to where it plays from already.
  if (provider != null && provider != playing?.provider) {
    await controller.reloadSong();
  }
}
