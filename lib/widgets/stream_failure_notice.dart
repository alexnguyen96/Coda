import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart' show pushPage;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/screens/settings/accounts_page.dart';
import 'package:mornye/screens/settings/extension_detail_page.dart';
import 'package:mornye/screens/settings/extensions_page.dart';
import 'package:mornye/services/app_navigation_service.dart';
import 'package:mornye/services/music_player_runtime.dart' show StreamFailure;
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/track_detail_actions.dart';

/// Why a song did not stream, in the person's words. [source] is the name of
/// the source that was asked.
String streamFailureText(
  AppLocalizations l10n,
  StreamFailure failed, {
  required String source,
}) {
  final title = failed.song.title;
  final reason = switch (failed.error.failure) {
    SongStreamFailure.noProvider => l10n.streamNoSource,
    SongStreamFailure.verification => l10n.streamNeedsVerification(source),
    SongStreamFailure.signIn => l10n.streamNeedsSignIn(source),
    SongStreamFailure.rateLimited => l10n.streamRateLimited(source),
    SongStreamFailure.notFound => l10n.streamNotFound(title),
    SongStreamFailure.offline => l10n.streamOffline(title),
    SongStreamFailure.cancelled ||
    SongStreamFailure.other => l10n.streamFailed(title),
  };
  return failed.skipped ? '$reason ${l10n.streamSkipped}' : reason;
}

/// Tells why a song did not stream, with what helps: the page of the
/// extension that asks for something, or the song's download.
ScaffoldFeatureController<SnackBar, SnackBarClosedReason>
showStreamFailureNotice(
  BuildContext context,
  WidgetRef ref,
  StreamFailure failed,
) {
  final l10n = context.l10n;
  final extensions = ref.read(extensionProvider).extensions;
  final error = failed.error;
  final extension = extensions
      .where((extension) => extension.id == error.provider)
      .firstOrNull;
  final account = ref
      .read(songAccountsProvider)
      .where((account) => account.id == error.provider)
      .firstOrNull;
  // The message floats over the pages, outside their navigator.
  BuildContext? pages() => AppNavigationService.rootNavigatorKey.currentContext;
  void open(Widget Function() page) {
    final context = pages();
    if (context != null) unawaited(pushPage<void>(context, (_) => page()));
  }

  final track = failed.song.catalogTrack;
  final downloads = extensions.any(
    (extension) => extension.enabled && extension.hasDownloadProvider,
  );
  final SnackBarAction? action = switch (error.failure) {
    SongStreamFailure.noProvider => SnackBarAction(
      label: l10n.streamOpenExtensions,
      onPressed: () => open(() => const ExtensionsPage()),
    ),
    SongStreamFailure.verification ||
    SongStreamFailure.signIn when extension != null => SnackBarAction(
      label: l10n.desktopMenuOpen,
      onPressed: () =>
          open(() => ExtensionDetailPage(extensionId: extension.id)),
    ),
    SongStreamFailure.signIn when account != null => SnackBarAction(
      label: l10n.desktopMenuOpen,
      onPressed: () => open(() => const AccountsPage()),
    ),
    SongStreamFailure.notFound ||
    SongStreamFailure.other when track != null && downloads => SnackBarAction(
      label: l10n.dialogDownload,
      onPressed: () {
        final context = pages();
        if (context != null) {
          unawaited(downloadSingleTrack(context, ref, track));
        }
      },
    ),
    _ => null,
  };
  return showAppSnackBar(
    context,
    content: Text(
      streamFailureText(
        l10n,
        failed,
        source: extension?.displayName ?? account?.name ?? l10n.streamTheSource,
      ),
    ),
    duration: Duration(seconds: action == null ? 4 : 6),
    action: action,
  );
}
