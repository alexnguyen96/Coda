import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/screens/player_page_sign_in_screen.dart';
import 'package:mornye/services/player_page/player_visit.dart';
import 'package:mornye/services/service_library/apple_music_client.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/spotify_session.dart';
import 'package:mornye/services/service_library/spotify_songs.dart';
import 'package:mornye/services/service_library/youtube_music_client.dart';
import 'package:mornye/widgets/account_keys_sheet.dart';
import 'package:mornye/widgets/account_logo.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/scrobble_settings.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/spotify_connect_sheet.dart';

AccountLogo serviceLogo(LibraryService service) => switch (service) {
  LibraryService.spotify => AccountLogo.spotify,
  LibraryService.appleMusic => AccountLogo.appleMusic,
  LibraryService.youtubeMusic => AccountLogo.youtubeMusic,
};

/// What to tell a person when [service] has failed with [problem].
String serviceProblemText(
  AppLocalizations l10n,
  LibraryService service,
  ServiceProblem problem, {
  bool connected = true,
  int? status,
}) => switch (problem) {
  ServiceProblem.offline => l10n.serviceOffline(service.label),
  ServiceProblem.slow => l10n.serviceSlow(service.label),
  ServiceProblem.signedOut
      when service == LibraryService.appleMusic && !connected =>
    l10n.serviceTokenRefused,
  ServiceProblem.signedOut => l10n.serviceSignedOut(service.label),
  ServiceProblem.refused => l10n.serviceRefused(service.label),
  ServiceProblem.nameless => l10n.serviceNameless(service.label),
  ServiceProblem.busy => l10n.serviceBusy(service.label),
  // The number says whose fault it is, for whoever is asked for help.
  ServiceProblem.unexpected when status != null && status >= 400 =>
    l10n.serviceUnexpectedCode(service.label, status),
  ServiceProblem.unexpected => l10n.serviceUnexpected(service.label),
};

/// How far a sync is.
String serviceProgressText(AppLocalizations l10n, ServiceLibraryState state) {
  final done = state.done, total = state.total;
  if (total == 0) return l10n.serviceReading;
  return switch (state.step) {
    ServiceStep.playlists => l10n.serviceReadingCount(done, total),
    ServiceStep.albums => l10n.serviceReadingAlbums(done, total),
    ServiceStep.artists => l10n.serviceReadingArtists(done, total),
    ServiceStep.albumSongs => l10n.serviceReadingAlbumSongs(done, total),
  };
}

/// The account at a music service whose library shows up in the Library.
class ServiceLibrarySettings extends ConsumerWidget {
  const ServiceLibrarySettings({
    super.key,
    required this.service,
    required this.onOpen,
  });

  final LibraryService service;

  /// Opens what the service listed.
  final VoidCallback onOpen;

  Future<void> _connect(BuildContext context, WidgetRef ref) =>
      switch (service) {
        LibraryService.spotify => connectSpotify(context, ref),
        LibraryService.appleMusic => _connectAppleMusic(context, ref),
        LibraryService.youtubeMusic => _connectOnPage(context, ref),
      };

  /// Shows the service's own page to sign in on, unless its player on this
  /// phone has been signed in already.
  Future<void> _connectOnPage(BuildContext context, WidgetRef ref) async {
    final signIn = ref.read(youTubeMusicSignInProvider);
    final account = ref.read(serviceLibraryProvider(service).notifier);
    final old = ref.read(serviceLibraryProvider(service)).problem;
    // What the page still has is no good any more.
    if (old == ServiceProblem.signedOut) await signIn.forget();
    if (!await signIn.done) {
      if (!context.mounted) return;
      final done = await PlayerPageSignInScreen.show(
        context,
        PlayerVisit(
          address: YouTubeMusicSignIn.address,
          rules: YouTubeMusicSignIn.rules,
          about: context.l10n.servicePageSignIn(service.label),
          done: () => signIn.done,
        ),
      );
      await signIn.leave();
      if (!done) return;
    }
    await account.usePage();
  }

  Future<void> _connectAppleMusic(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final account = ref.read(serviceLibraryProvider(service).notifier);
    final values = await showAccountKeysSheet(
      context,
      title: l10n.serviceConnect(service.label),
      help: l10n.appleTokenHelp,
      page: Uri.https('music.apple.com'),
      pageLabel: l10n.appleTokenPage,
      fields: [
        AccountKeyField(
          label: l10n.appleTokenLabel,
          secret: true,
          problem: (value) =>
              readMediaUserToken(value) == null ? l10n.appleTokenWrong : null,
        ),
      ],
    );
    if (values case [final token]) await account.useMediaUserToken(token);
  }

  Future<void> _disconnect(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final account = ref.read(serviceLibraryProvider(service).notifier);
    final remove = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppAlertDialog(
        title: Text(l10n.serviceDisconnectTitle(service.label)),
        content: Text(l10n.serviceDisconnectText),
        actions: [
          AppDialogAction(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.dialogCancel),
          ),
          AppDialogAction(
            isDestructive: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.serviceRemovePlaylists),
          ),
          AppDialogAction(
            filled: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.serviceKeepPlaylists),
          ),
        ],
      ),
    );
    if (remove != null) await account.signOut(removePlaylists: remove);
  }

  /// The code to enter at Spotify, large and with the way there.
  Widget _codeRow(BuildContext context, WidgetRef ref, SpotifyCode? code) {
    final l10n = context.l10n;
    return SettingsItem(
      key: const ValueKey('service-code'),
      icon: Icons.dialpad,
      title: code == null ? l10n.spotifyCodeWait : l10n.spotifyCode(code.code),
      subtitle: code == null ? null : l10n.spotifyCodeText(code.address),
      busy: code == null,
      onTap: code == null
          ? null
          : () => unawaited(_openPage(context, ref, code.page)),
    );
  }

  Future<void> _openPage(BuildContext context, WidgetRef ref, Uri page) async {
    var opened = false;
    try {
      opened = await ref.read(serviceBrowserProvider)(page);
    } on Object {
      // Told below. The code works on another device too.
    }
    if (opened || !context.mounted) return;
    showAppSnackBar(
      context,
      content: Text(context.l10n.announcementUnableToOpenLink),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final state = ref.watch(serviceLibraryProvider(service));
    final account = ref.read(serviceLibraryProvider(service).notifier);
    final name = service.label;
    final library = state.library;
    final problem = state.problem;
    final signIn = problem == ServiceProblem.signedOut && state.connected;
    final last = library.syncedAt?.toLocal();
    final locale = Localizations.localeOf(context).toString();
    return accountRows([
      SettingsItem(
        leading: AccountLogoTile(serviceLogo(service)),
        title: state.connecting
            ? l10n.serviceConnecting(name)
            : state.connected
            ? state.user!
            : l10n.serviceConnect(name),
        subtitle: state.byCode
            ? null
            : state.waiting
            ? l10n.serviceFinishInBrowser
            : state.connected && state.user != name
            ? name
            : state.connected
            ? null
            : service == LibraryService.youtubeMusic
            ? l10n.servicePageDescription(name)
            : l10n.serviceDescription(name),
        busy: state.connecting,
        onTap: !state.loaded || state.connected || state.waiting
            ? null
            : () => unawaited(_connect(context, ref)),
        showDivider: state.connected || state.waiting || problem != null,
      ),
      if (state.byCode) _codeRow(context, ref, state.code),
      if (state.waiting)
        SettingsItem(
          icon: Icons.close,
          title: l10n.dialogCancel,
          showChevron: false,
          onTap: () => unawaited(account.cancelSignIn()),
          showDivider: state.connected || problem != null,
        ),
      if (problem != null)
        SettingsItem(
          key: const ValueKey('service-problem'),
          icon: Icons.error_outline,
          iconColor: Theme.of(context).colorScheme.error,
          title: signIn
              ? l10n.serviceConnect(name)
              : serviceProblemText(
                  l10n,
                  service,
                  problem,
                  connected: state.connected,
                  status: state.status,
                ),
          subtitle: signIn ? l10n.serviceSignedOut(name) : null,
          onTap: signIn && !state.waiting
              ? () => unawaited(_connect(context, ref))
              : null,
          showDivider: state.connected,
        ),
      if (state.connected) ...[
        SettingsItem(
          icon: Icons.library_music_outlined,
          title: l10n.serviceLibraryRow(name),
          subtitle: l10n.serviceLibraryCounts(
            library.playlists.length,
            library.albums.length,
            library.artists.length,
          ),
          onTap: onOpen,
        ),
        SettingsItem(
          icon: Icons.sync,
          title: l10n.serviceSyncNow,
          subtitle: state.syncing
              ? serviceProgressText(l10n, state)
              : last == null
              ? null
              : [
                  l10n.serviceLastSync(
                    DateFormat.yMMMd(locale).add_jm().format(last),
                  ),
                  if (library.unread > 0) l10n.serviceUnread(library.unread),
                ].join('\n'),
          busy: state.syncing,
          showChevron: false,
          onTap: state.syncing ? null : () => unawaited(account.sync()),
        ),
        if (state.playsSongs) ...[
          _PlaySongsRow(onSignIn: () => unawaited(_connect(context, ref))),
        ],
        SettingsItem(
          icon: Icons.logout,
          title: l10n.serviceDisconnect(name),
          titleColor: Theme.of(context).colorScheme.error,
          showChevron: false,
          onTap: () => unawaited(_disconnect(context, ref)),
          showDivider: false,
        ),
      ],
    ]);
  }
}

/// Lets songs play with the person's Spotify account, and tells when they do
/// not.
class _PlaySongsRow extends ConsumerWidget {
  const _PlaySongsRow({required this.onSignIn});

  final VoidCallback onSignIn;

  static final _name = LibraryService.spotify.name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final on = ref.watch(
      settingsProvider.select(
        (settings) => settings.streamingServices.contains(_name),
      ),
    );
    final songs = ref.watch(spotifySongsProvider);
    final toggle = SettingsSwitchItem(
      key: const ValueKey('service-songs'),
      icon: Icons.play_circle_outline,
      title: l10n.spotifySongs,
      subtitle: l10n.spotifySongsDescription,
      value: on,
      onChanged: (on) {
        // Turning it on again gives an account another chance.
        unawaited(songs.signOut());
        ref.read(settingsProvider.notifier).setStreamingService(_name, on: on);
      },
    );
    if (!on) return toggle;
    return ValueListenableBuilder(
      valueListenable: songs.problem,
      builder: (context, problem, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          toggle,
          if (problem != null)
            SettingsItem(
              key: const ValueKey('service-songs-problem'),
              icon: Icons.error_outline,
              iconColor: Theme.of(context).colorScheme.error,
              title: switch (problem) {
                SpotifySongsProblem.signIn => l10n.spotifySongsSignIn,
                SpotifySongsProblem.premium => l10n.spotifySongsPremium,
              },
              onTap: problem == SpotifySongsProblem.signIn ? onSignIn : null,
            ),
        ],
      ),
    );
  }
}
