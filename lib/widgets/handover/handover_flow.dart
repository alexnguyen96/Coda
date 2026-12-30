import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/handover_provider.dart';
import 'package:mornye/services/backup_service.dart';
import 'package:mornye/services/code_scanner.dart';
import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_sender.dart';
import 'package:mornye/services/local_network_access.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/backup_restore_flow.dart';
import 'package:mornye/widgets/handover/handover_progress.dart';
import 'package:mornye/widgets/handover/handover_receive_dialog.dart';

final _log = AppLogger('HandoverFlow');

/// Scans the code on another phone and sends it everything there is.
Future<void> sendToAnotherPhone(BuildContext context, WidgetRef ref) async {
  final l10n = context.l10n;
  void say(String text) {
    if (context.mounted) showAppSnackBar(context, content: Text(text));
  }

  final String? text;
  try {
    text = await ref
        .read(codeScannerProvider)
        .scan(hint: l10n.handoverScanHint, close: l10n.dialogClose);
  } on CodeScannerException catch (error) {
    return say(switch (error.error) {
      CodeScannerError.permission => l10n.handoverScanPermission,
      CodeScannerError.failed => l10n.handoverScanFailed,
    });
  }
  if (text == null || !context.mounted) return;
  final code = HandoverCode.parse(text);
  if (code == null) {
    return say(l10n.handoverScanUnknown(l10n.handoverReceiveTitle));
  }
  final sure = await showAppConfirmDialog(
    context,
    title: l10n.handoverConfirmTitle,
    message: l10n.handoverConfirmMessage,
    confirmLabel: l10n.handoverConfirmButton,
  );
  if (!sure || !context.mounted) return;
  final result = await showAppDialog<_Sent>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SendDialog(code),
  );
  if (result == null) return;
  say(switch (result.error) {
    null => l10n.handoverSent,
    HandoverException(problem: HandoverProblem.notFound) =>
      l10n.handoverNotFound,
    HandoverException(problem: HandoverProblem.tooLarge) =>
      l10n.handoverTooLarge,
    HandoverException() => l10n.handoverNotTaken,
    LocalNetworkPermissionException() => l10n.networkErrorLocalPermission,
    final error => l10n.errorMessage(error),
  });
}

typedef _Sent = ({Object? error});

/// Sends, and closes with how it went; with nothing when it was cancelled.
class _SendDialog extends ConsumerStatefulWidget {
  const _SendDialog(this.code);

  final HandoverCode code;

  @override
  ConsumerState<_SendDialog> createState() => _SendDialogState();
}

class _SendDialogState extends ConsumerState<_SendDialog> {
  final _cancelled = Completer<void>();
  HandoverStage _stage = HandoverStage.looking;
  double? _done;

  @override
  void initState() {
    super.initState();
    unawaited(_send());
  }

  @override
  void dispose() {
    if (!_cancelled.isCompleted) _cancelled.complete();
    super.dispose();
  }

  Future<void> _send() async {
    Object? failure;
    try {
      await handOver(
        ref.read,
        widget.code,
        cancelled: _cancelled.future,
        onStage: (stage, done) {
          if (mounted) {
            setState(() {
              _stage = stage;
              _done = done;
            });
          }
        },
      );
    } on Object catch (error, stack) {
      if (!_cancelled.isCompleted) {
        _log.e('Sending failed: $error', error, stack);
      }
      failure = error;
    }
    if (mounted && !_cancelled.isCompleted) {
      Navigator.pop<_Sent>(context, (error: failure));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: false,
      child: AppAlertDialog(
        title: Text(l10n.handoverSendTitle),
        content: HandoverProgress(
          label: switch (_stage) {
            HandoverStage.looking => l10n.handoverLooking,
            HandoverStage.preparing => l10n.handoverPreparing,
            HandoverStage.sending => l10n.handoverSending,
          },
          done: _done,
        ),
        actions: [
          AppDialogAction(
            onPressed: () {
              _cancelled.complete();
              Navigator.pop(context);
            },
            child: Text(l10n.dialogCancel),
          ),
        ],
      ),
    );
  }
}

/// Shows a code for another phone to scan, and restores what that sends.
/// Returns whether all of it was restored. [onBusy] and [firstSetup] are as
/// in [pickAndRestoreBackup].
Future<bool> receiveFromAnotherPhone(
  BuildContext context,
  WidgetRef ref, {
  required ValueChanged<bool> onBusy,
  bool firstSetup = false,
}) async {
  final l10n = context.l10n;
  final bundle = await showAppDialog<HandoverBundle>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const HandoverReceiveDialog(),
  );
  if (bundle == null) return false;
  BackupBundle? backup;
  try {
    onBusy(true);
    backup = await BackupService.parseFile(bundle.backup.path);
  } on Object catch (error) {
    _log.w('Could not read what came: $error');
  } finally {
    // The sign-ins are read; the backup unpacked its own files.
    await bundle.dispose();
    onBusy(false);
  }
  if (!context.mounted) {
    await backup?.cleanup();
    return false;
  }
  if (backup == null) {
    showAppSnackBar(context, content: Text(l10n.backupInvalidFile));
    return false;
  }
  final accounts = handoverAccountNames(bundle.accounts);
  return restoreBackupBundle(
    context,
    ref,
    backup,
    onBusy: onBusy,
    firstSetup: firstSetup,
    extra: (
      contents: [
        if (accounts.names.isNotEmpty)
          (
            icon: Icons.account_circle_outlined,
            label: l10n.handoverContentsAccounts(accounts.names.join(', ')),
          ),
        if (accounts.keys > 0)
          (
            icon: Icons.vpn_key_outlined,
            label: l10n.handoverContentsKeys(accounts.keys),
          ),
      ],
      restore: () =>
          importHandoverAccounts(ref.read, ref.invalidate, bundle.accounts),
    ),
  );
}
