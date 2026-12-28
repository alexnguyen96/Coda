import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_text_field.dart';

/// Asks for one line of text (a name, a link) in the app's dialog style.
/// Returns the trimmed text, or null when cancelled. The confirm action
/// stays disabled while the field is empty.
Future<String?> showLinkTextInputDialog(
  BuildContext context, {
  required String title,
  String? message,
  required String label,
  required String confirmLabel,
  String initialValue = '',
  String? hint,
  int? maxLength,
  TextInputType? keyboardType,
  bool secret = false,
}) => showAppDialog<String>(
  context: context,
  // A stray tap beside the dialog would drop the typed text.
  barrierDismissible: false,
  builder: (context) => _LinkTextInputDialog(
    title: title,
    message: message,
    label: label,
    confirmLabel: confirmLabel,
    initialValue: initialValue,
    hint: hint,
    maxLength: maxLength,
    keyboardType: keyboardType,
    secret: secret,
  ),
);

class _LinkTextInputDialog extends StatefulWidget {
  const _LinkTextInputDialog({
    required this.title,
    this.message,
    required this.label,
    required this.confirmLabel,
    required this.initialValue,
    this.hint,
    this.maxLength,
    this.keyboardType,
    this.secret = false,
  });

  final String title;
  final String? message;
  final String label;
  final String confirmLabel;
  final String initialValue;
  final String? hint;
  final int? maxLength;
  final TextInputType? keyboardType;

  /// Whether what is typed stays hidden.
  final bool secret;

  @override
  State<_LinkTextInputDialog> createState() => _LinkTextInputDialogState();
}

class _LinkTextInputDialogState extends State<_LinkTextInputDialog> {
  late final _controller = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isNotEmpty) Navigator.pop(context, text);
  }

  Widget _field() => widget.secret
      ? TextField(
          controller: _controller,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint,
          ),
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        )
      : AppTextField(
          controller: _controller,
          label: widget.label,
          hint: widget.hint,
          maxLength: widget.maxLength,
          keyboardType: widget.keyboardType,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        );

  @override
  Widget build(BuildContext context) => AppAlertDialog(
    title: Text(widget.title),
    content: widget.message == null
        ? _field()
        : SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.message!,
                  textAlign: context.isCoda && !isDesktopPlatform
                      ? TextAlign.center
                      : null,
                ),
                const SizedBox(height: 16),
                _field(),
              ],
            ),
          ),
    actions: [
      AppDialogAction(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.dialogCancel),
      ),
      AppDialogAction(
        filled: true,
        onPressed: _controller.text.trim().isEmpty ? null : _submit,
        child: Text(widget.confirmLabel),
      ),
    ],
  );
}
