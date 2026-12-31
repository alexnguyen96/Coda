import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoColors, CupertinoDynamicColor;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/screens/player_page_sign_in_screen.dart';
import 'package:mornye/services/cast_output.dart';
import 'package:mornye/services/music_player_service.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/spotify_connect/connect_here.dart';
import 'package:mornye/services/spotify_connect/spotify_connect.dart';
import 'package:mornye/services/spotify_connect/spotify_page_rules.dart';
import 'package:mornye/theme/app_motion.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/desktop/desktop_sheet_controls.dart';
import 'package:mornye/widgets/desktop/link_text_input_dialog.dart';
import 'package:mornye/widgets/settings_group.dart'
    show materialRefreshedLayout;
import 'package:mornye/widgets/sheet_choice_settle.dart';

/// The protocol names of [kinds] (every named kind when null) as one phrase,
/// such as "Google Cast, AirPlay, DLNA, FCast and BluOS". With [output],
/// also those only it has.
String castKindNames(
  AppLocalizations l10n, [
  Set<CastKind>? kinds,
  CastOutput? output,
]) {
  var names = [
    for (final kind in output?.namedAmong(kinds) ?? CastKind.named)
      if (kinds == null || kinds.contains(kind)) kind.label!,
  ];
  if (names.isEmpty) names = [...?kinds?.map((kind) => kind.label).nonNulls];
  if (names.length < 2) return names.join();
  return l10n.audioOutputCastKindList(
    names.sublist(0, names.length - 1).join(', '),
    names.last,
  );
}

/// The app's own receiver list, of [kinds] or of every kind when null: all
/// of them on iOS and desktop, the ones Google's dialog does not offer on
/// Android. Looks for receivers while open; a row connects on tap and closes
/// the sheet, and a connected session offers Stop Casting.
Future<void> showCastDevicePicker(
  BuildContext context, {
  CastOutput? output,
  Set<CastKind>? kinds,
}) => showAppModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useRootNavigator: true,
  builder: (_) =>
      CastDevicePage(output: output ?? CastOutput.instance, kinds: kinds),
);

/// The sheet of [showCastDevicePicker], also a page after another.
class CastDevicePage extends StatelessWidget {
  const CastDevicePage({super.key, required this.output, this.kinds});

  final CastOutput output;

  /// See [CastDeviceList.kinds].
  final Set<CastKind>? kinds;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final kinds = this.kinds;
    return AppBottomSheet(
      title: kinds == null || kinds.contains(CastKind.cast)
          ? l10n.audioOutputCast
          : l10n.audioOutputCastOther,
      subtitle: l10n.audioOutputCastDescription(
        castKindNames(l10n, kinds, output),
      ),
      child: CastDeviceList(output: output, kinds: kinds),
    );
  }
}

class CastDeviceList extends StatefulWidget {
  const CastDeviceList({super.key, required this.output, this.kinds});

  final CastOutput output;

  /// The kinds listed; every kind when null.
  final Set<CastKind>? kinds;

  @override
  State<CastDeviceList> createState() => _CastDeviceListState();
}

class _CastDeviceListState extends State<CastDeviceList>
    with SingleTickerProviderStateMixin, SheetChoiceSettle {
  /// How long an empty list waits before it says nothing was found.
  static const _patience = Duration(seconds: 15);
  static const _still = AppMotionSpec(Duration.zero, Curves.linear);

  String? _connecting;
  Timer? _emptyTimer;
  bool _nothingFound = false;

  /// Why the last connect failed. It shows in the sheet, as a page message
  /// would be painted behind it.
  String? _notice;

  List<CastDevice> get _devices => [
    for (final device in widget.output.devices)
      if (widget.kinds == null || widget.kinds!.contains(device.kind)) device,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_discover(true));
    widget.output.addListener(_watchEmpty);
    _watchEmpty();
  }

  @override
  void dispose() {
    _emptyTimer?.cancel();
    widget.output.removeListener(_watchEmpty);
    unawaited(_discover(false));
    super.dispose();
  }

  /// Starts the wait while no device is listed; a listed device resets it.
  void _watchEmpty() {
    if (_devices.isNotEmpty) {
      _emptyTimer?.cancel();
      _emptyTimer = null;
      _nothingFound = false;
    } else if (_emptyTimer == null && !_nothingFound) {
      _emptyTimer = Timer(_patience, () {
        _emptyTimer = null;
        if (mounted) setState(() => _nothingFound = true);
      });
    }
  }

  Future<void> _discover(bool on) async {
    try {
      await widget.output.discover(on, kinds: widget.kinds);
    } on Object catch (error) {
      AppLogger(
        'Cast',
      ).w('Could not ${on ? 'start' : 'stop'} discovery: $error');
    }
  }

  /// Asks for what [reason] says the receiver wants. [again] is set when
  /// what was given before did not open it.
  Future<({String? code, String? password})?> _ask(
    CastDevice device,
    String reason, {
    required bool again,
  }) async {
    final l10n = context.l10n;
    final coded = reason.contains('AIRPLAY_CODE_REQUIRED');
    if (!coded && !reason.contains('AIRPLAY_PASSWORD_REQUIRED')) return null;
    final text = await showLinkTextInputDialog(
      context,
      title: device.name,
      message: switch ((coded, again)) {
        (true, false) => l10n.audioOutputAirplayCode(device.name),
        (true, true) => l10n.audioOutputAirplayCodeAgain(device.name),
        (false, false) => l10n.audioOutputAirplayPassword(device.name),
        (false, true) => l10n.audioOutputAirplayPasswordAgain,
      },
      label: coded ? l10n.audioOutputAirplayCodeLabel : l10n.subsonicPassword,
      confirmLabel: l10n.audioOutputAirplayConnect,
      keyboardType: coded ? TextInputType.number : null,
      secret: !coded,
    );
    if (text == null) return null;
    return coded ? (code: text, password: null) : (code: null, password: text);
  }

  /// Shows the player of this phone for a sign-in of its own.
  Future<bool> _signInHere() async =>
      await Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (context) => PlayerPageSignInScreen(
            address: ConnectHere.signIn,
            rules: spotifyPageRules,
            about: context.l10n.audioOutputConnectSignIn,
            signedIn: () => PlayerPage.instance.hasCookie(
              ConnectHere.player,
              ConnectHere.pass,
            ),
          ),
        ),
      ) ??
      false;

  Future<void> _connect(
    CastDevice device, {
    String? code,
    String? password,
  }) async {
    if (_connecting != null || choiceSettling) return;
    final output = widget.output;
    if (output.connected && output.deviceId == device.id) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _connecting = device.id;
      _notice = null;
    });
    try {
      // The player moves its queue to the receiver once the session reports in.
      if (identical(output, CastOutput.instance)) await initMusicPlayer();
      await output.connect(device.id, code: code, password: password);
      // Material shows the receiver checked before the sheet closes.
      if (mounted) {
        settleThen(
          () => Navigator.pop(context),
          show: () => _connecting = null,
        );
      }
    } on Object catch (error) {
      AppLogger('Cast').w('Could not connect to ${device.name}: $error');
      if (!mounted) return;
      final l10n = context.l10n;
      final message = error is PlatformException ? error.message ?? '' : '';
      if (message.contains(SpotifyConnect.signIn)) {
        final signedIn = await _signInHere();
        if (!mounted) return;
        setState(() => _connecting = null);
        return signedIn ? _connect(device) : null;
      }
      final again = code != null || password != null;
      setState(() => _connecting = null);
      final given = await _ask(device, message, again: again);
      if (!mounted) return;
      if (given != null) {
        return _connect(device, code: given.code, password: given.password);
      }
      setState(() {
        _notice = switch (message) {
          _ when message.contains('BLUOS_PRIMARY_REQUIRED') =>
            l10n.audioOutputBluosPrimary,
          _ when message.contains('BLUOS_SETUP_REQUIRED') =>
            l10n.audioOutputBluosSetup,
          _ when message.contains('AIRPLAY_PAIRING_REQUIRED') =>
            l10n.audioOutputAirplayPairing(device.name),
          // The question was put off, which needs no comment.
          _
              when message.contains('AIRPLAY_CODE_REQUIRED') ||
                  message.contains('AIRPLAY_PASSWORD_REQUIRED') =>
            null,
          _ when message.contains(SpotifyConnect.grouped) =>
            l10n.audioOutputConnectGrouped(device.name),
          _ when message.contains(SpotifyConnect.strange) =>
            l10n.audioOutputConnectStrange,
          _ when message.contains(SpotifyConnect.refused) =>
            l10n.audioOutputConnectRefused(device.name),
          _ when message.contains('AIRPLAY_BUSY') =>
            l10n.audioOutputAirplayBusy(device.name),
          _ => l10n.audioOutputCastConnectFailed(device.name),
        };
      });
    }
  }

  Future<void> _stop() async {
    try {
      await widget.output.command('disconnect');
    } on Object catch (error) {
      AppLogger('Cast').w('Could not end Cast session: $error');
    }
    if (mounted) settleThen(() => Navigator.pop(context));
  }

  static IconData _icon(CastDevice device, bool connected) =>
      switch (device.kind) {
        _ when device.id == SpotifyConnect.here => Icons.smartphone,
        CastKind.airplay ||
        CastKind.dlna ||
        CastKind.bluos ||
        CastKind.spotify => Icons.speaker_outlined,
        _ => connected ? Icons.cast_connected : Icons.cast,
      };

  /// The protocol, then the model when the receiver gives one.
  static Widget? _describe(CastDevice device) {
    final text = [
      ?device.kind.label,
      if (device.model.isNotEmpty) device.model,
    ].join(' · ');
    return text.isEmpty ? null : Text(text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final kinds = widget.kinds;
    return ListenableBuilder(
      listenable: widget.output,
      builder: (context, _) {
        final output = widget.output;
        final devices = _devices;
        // A session of a kind this sheet does not list belongs to another row.
        final connected =
            output.connected && (kinds == null || kinds.contains(output.kind));
        if (context.isMornye && isDesktopPlatform) {
          return _desktop(context, devices, connected: connected);
        }
        final refreshed = materialRefreshedLayout(context);
        final swap = AppMotion.effectsFast(context, _still);
        // Material eases between the glyph and the spinner of a receiver
        // being reached.
        Widget leading(CastDevice device) {
          final live = connected && output.deviceId == device.id;
          if (!refreshed) {
            return _connecting == device.id
                ? const AppLoadingIndicator(size: 24, strokeWidth: 2.5)
                : Icon(_icon(device, live));
          }
          return AnimatedSwitcher(
            duration: swap.duration,
            switchInCurve: swap.curve,
            switchOutCurve: swap.leaving,
            child: _connecting == device.id
                ? const AppLoadingIndicator(
                    key: ValueKey('connecting'),
                    size: 24,
                    strokeWidth: 2.5,
                  )
                : AppIcon.adaptive(
                    _icon(device, live),
                    key: ValueKey(_icon(device, live)),
                  ),
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (devices.isEmpty)
              Padding(
                key: const ValueKey('cast-device-searching'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: Row(
                  children: [
                    const AppLoadingIndicator(size: 24, strokeWidth: 2.5),
                    const SizedBox(width: 16),
                    Expanded(
                      // The search goes on after it says nothing was found.
                      child: Text(
                        _nothingFound
                            ? l10n.audioOutputCastNothingFound
                            : l10n.audioOutputCastSearching(
                                castKindNames(l10n, kinds, widget.output),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            if (devices.isNotEmpty || connected)
              AppSheetOptions(
                children: [
                  for (final device in devices)
                    AppSheetOption.choice(
                      key: ValueKey('cast-device-${device.id}'),
                      title: Text(device.name),
                      subtitle: _describe(device),
                      leading: leading(device),
                      selected: connected && output.deviceId == device.id,
                      onTap: () => _connect(device),
                    ),
                  if (connected)
                    AppSheetOption(
                      key: const ValueKey('cast-stop'),
                      title: Text(l10n.audioOutputStopCasting),
                      leading: const Icon(Icons.stop_circle_outlined),
                      onTap: _stop,
                    ),
                ],
              ),
            if (_notice case final notice?)
              Padding(
                key: const ValueKey('cast-notice'),
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: Text(
                    notice,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        );
      },
    );
  }

  /// The list on a computer panel: the shared small rows, a quiet centered
  /// line while searching, a 12 pt red notice and a Done push button.
  Widget _desktop(
    BuildContext context,
    List<CastDevice> devices, {
    required bool connected,
  }) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final output = widget.output;
    final quiet = TextStyle(
      fontSize: 12,
      height: 15 / 12,
      color: colors.onSurfaceVariant,
    );
    return Column(
      key: const ValueKey('cast-device-desktop'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (devices.isEmpty)
          Padding(
            key: const ValueKey('cast-device-searching'),
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 6),
            // The spinner rides the line; the search goes on after it says
            // nothing was found.
            child: Text.rich(
              TextSpan(
                children: [
                  const WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(end: 8),
                      child: AppLoadingIndicator(size: 12, strokeWidth: 1.5),
                    ),
                  ),
                  TextSpan(
                    text: _nothingFound
                        ? l10n.audioOutputCastNothingFound
                        : l10n.audioOutputCastSearching(
                            castKindNames(l10n, widget.kinds, output),
                          ),
                  ),
                ],
              ),
              textAlign: TextAlign.center,
              style: quiet,
            ),
          ),
        if (devices.isNotEmpty || connected)
          AppSheetOptions(
            children: [
              for (final device in devices)
                AppSheetOption.choice(
                  key: ValueKey('cast-device-${device.id}'),
                  title: Text(device.name),
                  subtitle: _describe(device),
                  leading: _connecting == device.id
                      ? const AppLoadingIndicator(size: 14, strokeWidth: 1.5)
                      : Icon(
                          _icon(
                            device,
                            connected && output.deviceId == device.id,
                          ),
                        ),
                  selected: connected && output.deviceId == device.id,
                  onTap: () => _connect(device),
                ),
              if (connected)
                AppSheetOption(
                  key: const ValueKey('cast-stop'),
                  title: Text(l10n.audioOutputStopCasting),
                  leading: const Icon(Icons.stop_circle_outlined),
                  onTap: _stop,
                ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_notice case final notice?)
                Padding(
                  key: const ValueKey('cast-notice'),
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    notice,
                    style: quiet.copyWith(
                      color: CupertinoDynamicColor.resolve(
                        CupertinoColors.systemRed,
                        context,
                      ),
                    ),
                  ),
                ),
              DesktopSheetButtons(
                children: [
                  DesktopPushButton(
                    label: l10n.dialogDone,
                    onPressed: () => Navigator.maybePop(context),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
