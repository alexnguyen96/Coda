import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/handover_provider.dart';
import 'package:mornye/services/handover/handover_receiver.dart';
import 'package:mornye/services/local_network_access.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/handover/handover_progress.dart';
import 'package:mornye/widgets/link/link_pairing_qr.dart';

final _log = AppLogger('HandoverReceive');

/// Waits for another phone behind a code, and closes with what it sent.
class HandoverReceiveDialog extends ConsumerStatefulWidget {
  const HandoverReceiveDialog({super.key});

  @override
  ConsumerState<HandoverReceiveDialog> createState() =>
      _HandoverReceiveDialogState();
}

class _HandoverReceiveDialogState extends ConsumerState<HandoverReceiveDialog> {
  late HandoverReceiver _receiver;
  String? _code;

  /// Why nothing can come: the code ran out, or there never was one.
  String? _problem;

  @override
  void initState() {
    super.initState();
    // The code has to stay on, and an iPhone that locks stops listening.
    unawaited(_stayAwake(true));
    _open();
  }

  @override
  void dispose() {
    unawaited(_stayAwake(false));
    unawaited(_receiver.close());
    super.dispose();
  }

  static Future<void> _stayAwake(bool on) async {
    try {
      await PlatformBridge.setScreenAwake(on);
    } on Object catch (error) {
      _log.d('The screen keeps its own time: ${error.runtimeType}');
    }
  }

  void _open() {
    final receiver = _receiver = ref.read(handoverReceiverProvider)();
    unawaited(_wait(receiver));
  }

  Future<void> _wait(HandoverReceiver receiver) async {
    try {
      final code = await receiver.open();
      if (!mounted) return;
      setState(() => _code = code.text);
    } on Object catch (error) {
      _log.w('Could not wait for another phone: ${error.runtimeType}');
      if (!mounted) return;
      final l10n = context.l10n;
      setState(
        () => _problem = switch (error) {
          HandoverOfflineException() => l10n.handoverOffline,
          LocalNetworkPermissionException() => l10n.networkErrorLocalPermission,
          _ => l10n.errorMessage(error),
        },
      );
      return;
    }
    final bundle = await receiver.received;
    if (!mounted) {
      await bundle?.dispose();
    } else if (bundle != null) {
      Navigator.pop(context, bundle);
    } else {
      setState(() => _problem = context.l10n.handoverExpired);
    }
  }

  void _again() {
    unawaited(_receiver.close());
    setState(() => _code = _problem = null);
    _open();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppAlertDialog(
      title: Text(l10n.handoverReceiveTitle),
      content: SingleChildScrollView(
        child: ValueListenableBuilder(
          valueListenable: _receiver.progress,
          builder: (context, done, _) => switch ((_problem, _code)) {
            (final problem?, _) => Text(problem),
            (_, null) => const Padding(
              padding: EdgeInsets.all(48),
              child: Center(child: AppLoadingIndicator()),
            ),
            _ when done != null => HandoverProgress(
              label: l10n.handoverReceiving,
              done: done,
            ),
            (_, final code?) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.handoverReceiveHint(
                    l10n.backupTitle,
                    l10n.handoverSendTitle,
                  ),
                ),
                const SizedBox(height: 16),
                LinkPairingQr(code, key: const ValueKey('handover-code')),
              ],
            ),
          },
        ),
      ),
      actions: [
        AppDialogAction(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.dialogCancel),
        ),
        if (_problem != null)
          AppDialogAction(onPressed: _again, child: Text(l10n.dialogRetry)),
      ],
    );
  }
}
