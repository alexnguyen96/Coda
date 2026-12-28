import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_bottom_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/coda/coda_paper_edge.dart';
import 'package:url_launcher/url_launcher.dart';

/// One value of an account the person made with a service, such as an API key.
class AccountKeyField {
  const AccountKeyField({
    required this.label,
    this.value = '',
    this.secret = false,
    this.required = true,
    this.problem,
  });

  final String label;
  final String value;
  final bool secret;
  final bool required;

  /// What is wrong with a value, or null when it can be saved.
  final String? Function(String value)? problem;

  String? _problemOf(String value) =>
      value.isEmpty ? null : problem?.call(value);
}

/// Asks for the keys a service gave the person, with a way to the page that
/// hands them out. That page may need a value in turn, the [handed] one. The
/// answer has a value for each of [fields], or is null when the sheet was
/// closed.
Future<List<String>?> showAccountKeysSheet(
  BuildContext context, {
  required String title,
  required String help,
  required List<AccountKeyField> fields,
  required Uri page,
  required String pageLabel,
  ({String label, String value})? handed,
  Future<bool> Function(Uri url)? openBrowser,
}) => showAppScrollableBottomSheet<List<String>>(
  context: context,
  title: title,
  dialogSize: AppDialogSize.compact,
  builder: (_, scrollController) => _AccountKeysSheet(
    scrollController: scrollController,
    help: help,
    fields: fields,
    page: page,
    pageLabel: pageLabel,
    handed: handed,
    openBrowser:
        openBrowser ??
        (url) => launchUrl(url, mode: LaunchMode.externalApplication),
  ),
);

class _AccountKeysSheet extends StatefulWidget {
  const _AccountKeysSheet({
    required this.scrollController,
    required this.help,
    required this.fields,
    required this.page,
    required this.pageLabel,
    required this.handed,
    required this.openBrowser,
  });

  final ScrollController scrollController;
  final String help;
  final List<AccountKeyField> fields;
  final Uri page;
  final String pageLabel;
  final ({String label, String value})? handed;
  final Future<bool> Function(Uri url) openBrowser;

  @override
  State<_AccountKeysSheet> createState() => _AccountKeysSheetState();
}

class _AccountKeysSheetState extends State<_AccountKeysSheet> {
  late final _values = [
    for (final field in widget.fields) TextEditingController(text: field.value),
  ];
  bool _cannotOpen = false;

  @override
  void dispose() {
    for (final value in _values) {
      value.dispose();
    }
    super.dispose();
  }

  bool get _complete => widget.fields.indexed.every((entry) {
    final value = _values[entry.$1].text.trim();
    return (!entry.$2.required || value.isNotEmpty) &&
        entry.$2._problemOf(value) == null;
  });

  Widget _problem(int index) => ValueListenableBuilder(
    valueListenable: _values[index],
    builder: (context, value, _) {
      final problem = widget.fields[index]._problemOf(value.text.trim());
      final theme = Theme.of(context);
      return problem == null
          ? const SizedBox(height: 12)
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  problem,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            );
    },
  );

  /// The value the person takes along to the page.
  Widget _handed(({String label, String value}) handed) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  handed.label,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                SelectableText(
                  handed.value,
                  style: theme.textTheme.bodyLarge,
                  textDirection: TextDirection.ltr,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: MaterialLocalizations.of(context).copyButtonLabel,
            icon: const AppIcon(Icons.copy_outlined),
            onPressed: () => unawaited(_copy(handed.value)),
          ),
        ],
      ),
    );
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    showAppSnackBar(
      context,
      content: Text(context.l10n.trackCopiedToClipboard),
    );
  }

  void _save() {
    if (!_complete) return;
    Navigator.pop(context, [for (final value in _values) value.text.trim()]);
  }

  Future<void> _openPage() async {
    var opened = false;
    try {
      opened = await widget.openBrowser(widget.page);
    } on Object {
      // Reported below.
    }
    if (mounted) setState(() => _cannotOpen = !opened);
  }

  Future<void> _paste(TextEditingController value) async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    value
      ..text = text
      ..selection = TextSelection.collapsed(offset: text.length);
  }

  Widget _field(int index) {
    final field = widget.fields[index];
    final last = index == widget.fields.length - 1;
    final action = last ? TextInputAction.done : TextInputAction.next;
    final paste = IconButton(
      tooltip: context.l10n.actionPaste,
      icon: const AppIcon(Icons.content_paste_outlined),
      onPressed: () => unawaited(_paste(_values[index])),
    );
    void submitted(String _) {
      if (last) _save();
    }

    if (context.isMornye) {
      return CupertinoTextField(
        controller: _values[index],
        autofocus: index == 0,
        obscureText: field.secret,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        placeholder: field.label,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: MornyeTheme.cardFill(context),
          borderRadius: Corners.circular(12),
          border: CodaPaperEdge.border(context),
        ),
        style: Theme.of(context).textTheme.bodyLarge,
        suffix: paste,
        textInputAction: action,
        onSubmitted: submitted,
      );
    }
    return TextField(
      controller: _values[index],
      autofocus: index == 0,
      obscureText: field.secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(labelText: field.label, suffixIcon: paste),
      textInputAction: action,
      onSubmitted: submitted,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Steps to follow, so all of them show.
          Text(
            widget.help,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          if (widget.handed case final handed?) _handed(handed),
          for (var index = 0; index < widget.fields.length; index++) ...[
            _field(index),
            _problem(index),
          ],
          if (_cannotOpen)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  l10n.announcementUnableToOpenLink,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ),
          ListenableBuilder(
            listenable: Listenable.merge(_values),
            builder: (context, _) => AppSheetActions(
              helper: AppDialogAction(
                onPressed: () => unawaited(_openPage()),
                child: Text(widget.pageLabel),
              ),
              actions: [
                AppDialogAction(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.dialogCancel),
                ),
                AppDialogAction(
                  filled: true,
                  onPressed: _complete ? _save : null,
                  child: Text(l10n.dialogSave),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
