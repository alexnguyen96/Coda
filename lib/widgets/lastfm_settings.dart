import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/lastfm/lastfm_api.dart';
import 'package:mornye/services/lastfm/lastfm_service.dart';
import 'package:mornye/widgets/account_keys_sheet.dart';
import 'package:mornye/widgets/account_logo.dart';
import 'package:mornye/widgets/scrobble_settings.dart';
import 'package:mornye/widgets/settings_group.dart';

/// A Last.fm-compatible service, signed in through its approval page.
class LastfmSettings extends StatefulWidget {
  const LastfmSettings({
    super.key,
    required this.service,
    this.serviceName,
    this.logo = AccountLogo.lastfm,
    this.run,
  });

  final LastfmService service;

  /// The name of a compatible service such as Libre.fm; null for Last.fm.
  final String? serviceName;

  final AccountLogo logo;

  /// Its place in a run of accounts drawn as one group; null for its own.
  final AccountRun? run;

  @override
  State<LastfmSettings> createState() => _LastfmSettingsState();
}

class _LastfmSettingsState extends State<LastfmSettings> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.service.initialize());
  }

  @override
  void didUpdateWidget(LastfmSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      unawaited(widget.service.initialize());
    }
  }

  /// Takes the person's own API account, and goes on to connect with it.
  Future<void> _enterKeys() async {
    final l10n = context.l10n;
    final values = await showAccountKeysSheet(
      context,
      title: l10n.lastfmKeysTitle,
      help: l10n.lastfmKeysHelp,
      page: Uri.https('www.last.fm', '/api/account/create'),
      pageLabel: l10n.lastfmKeysCreate,
      fields: [
        AccountKeyField(label: l10n.lastfmKeyLabel),
        AccountKeyField(label: l10n.lastfmSecretLabel, secret: true),
      ],
    );
    if (values == null || !mounted) return;
    final [key, secret] = values;
    await widget.service.useKeys(
      LastfmCredentials(apiKey: key, apiSecret: secret),
    );
    if (mounted) await widget.service.beginConnection();
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final l10n = context.l10n;
    final labels = switch (widget.serviceName) {
      final name? => ScrobbleSettingsLabels.named(l10n, name),
      null => ScrobbleSettingsLabels.lastfm(l10n),
    };
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final rows = scrobbleAccountRows(context, service, labels);
        final needsKeys = service.takesKeys && !service.configured;
        // Last.fm ties an account to the key it was connected with, so that
        // one stays. Without a key nothing works, connected or not.
        final offersKeys =
            needsKeys ||
            service.takesKeys &&
                !service.connected &&
                !service.awaitingAuthorization;
        return accountRows(run: widget.run, [
          SettingsItem(
            leading: AccountLogoTile(widget.logo),
            trailing: accountCheck(context, service),
            title: service.connected
                ? service.username!
                : service.busy
                ? labels.connecting
                : service.awaitingAuthorization
                ? l10n.lastfmFinishConnection
                : labels.connect,
            subtitle: !service.configured && !needsKeys
                ? labels.unavailable
                : service.awaitingAuthorization
                ? l10n.lastfmAuthorizeHelp
                : labels.description,
            onTap:
                service.busy ||
                    !service.configured && !needsKeys ||
                    service.connected
                ? null
                : () => unawaited(
                    needsKeys
                        ? _enterKeys()
                        : service.awaitingAuthorization
                        ? service.finishConnection()
                        : service.beginConnection(),
                  ),
            showDivider:
                service.awaitingAuthorization || offersKeys || rows.isNotEmpty,
          ),
          if (offersKeys)
            SettingsItem(
              key: const ValueKey('lastfm-keys'),
              icon: Icons.key_outlined,
              title: l10n.lastfmKeysTitle,
              subtitle: needsKeys
                  ? l10n.lastfmKeysNeeded
                  : service.ownKeys
                  ? l10n.lastfmKeysYours
                  : l10n.lastfmKeysBuiltIn,
              onTap: service.busy ? null : () => unawaited(_enterKeys()),
              showDivider: rows.isNotEmpty,
            ),
          if (service.awaitingAuthorization)
            SettingsItem(
              icon: Icons.close,
              title: l10n.dialogCancel,
              onTap: service.cancelConnection,
              showDivider: rows.isNotEmpty,
            ),
          ...rows,
        ]);
      },
    );
  }
}
