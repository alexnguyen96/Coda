import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/services/service_library/spotify_sign_in.dart';
import 'package:mornye/widgets/account_keys_sheet.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';

enum _Way { browser, code, ownApp }

/// Lets the person choose how to sign in at Spotify, and starts it.
Future<void> connectSpotify(BuildContext context, WidgetRef ref) async {
  final l10n = context.l10n;
  final account = ref.read(
    serviceLibraryProvider(LibraryService.spotify).notifier,
  );
  final way = await showAppScrollableBottomSheet<_Way>(
    context: context,
    title: l10n.serviceConnect(LibraryService.spotify.label),
    dialogSize: AppDialogSize.compact,
    builder: (_, controller) => _Ways(controller: controller),
  );
  if (way == null || !context.mounted) return;
  switch (way) {
    case _Way.browser:
      await account.beginSpotify(
        farewell: l10n.spotifySignInDone,
        back: l10n.spotifyBack,
      );
    case _Way.code:
      await account.connectSpotifyByCode();
    case _Way.ownApp:
      final clientId = await _askForApp(context, account);
      if (clientId == null) return;
      await account.beginSpotify(
        clientId: clientId,
        farewell: l10n.spotifySignInDone,
        back: l10n.spotifyBack,
      );
  }
}

/// The id of the app the person made on Spotify's page for developers.
Future<String?> _askForApp(
  BuildContext context,
  ServiceLibraryNotifier account,
) async {
  final l10n = context.l10n;
  String? known;
  try {
    known = await account.spotifyApp();
  } on Object {
    // The person can enter it again.
  }
  if (!context.mounted) return null;
  final values = await showAccountKeysSheet(
    context,
    title: l10n.spotifyByApp,
    help: l10n.spotifyAppHelp,
    page: Uri.https('developer.spotify.com', '/dashboard'),
    pageLabel: l10n.spotifyDashboard,
    handed: (
      label: l10n.spotifyRedirect,
      value: ServiceLibraryNotifier.spotifyRedirect,
    ),
    fields: [
      AccountKeyField(
        label: l10n.spotifyClientId,
        value: known ?? '',
        problem: (value) => SpotifySignIn.isClientId(value.toLowerCase())
            ? null
            : l10n.spotifyClientIdWrong,
      ),
    ],
  );
  return values?.single.toLowerCase();
}

class _Ways extends StatelessWidget {
  const _Ways({required this.controller});

  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    Widget way(_Way way, IconData icon, String title, String text) =>
        AppSheetOption(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(text),
          onTap: () => Navigator.pop(context, way),
        );
    return SingleChildScrollView(
      controller: controller,
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
            child: Text(
              l10n.spotifyConnectHelp,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          AppSheetOptions(
            children: [
              way(
                _Way.browser,
                Icons.login,
                l10n.spotifyByBrowser,
                l10n.spotifyByBrowserText,
              ),
              way(
                _Way.code,
                Icons.dialpad,
                l10n.spotifyByCode,
                l10n.spotifyByCodeText,
              ),
              way(
                _Way.ownApp,
                Icons.vpn_key_outlined,
                l10n.spotifyByApp,
                l10n.spotifyByAppText,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
