import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/widgets/extension_web_view.dart';

/// A website an extension wants the listener to sign in on. It ends with
/// `{url}`, the address the site came back to, or with `{error}`.
class ExtensionSignInScreen extends ConsumerStatefulWidget {
  const ExtensionSignInScreen({
    super.key,
    required this.extension,
    required this.signIn,
  });

  final Extension extension;
  final WebSignIn signIn;

  @override
  ConsumerState<ExtensionSignInScreen> createState() =>
      _ExtensionSignInScreenState();
}

class _ExtensionSignInScreenState extends ConsumerState<ExtensionSignInScreen> {
  late String _host = widget.signIn.url.host;
  bool _done = false;

  void _end(Map<String, String> result) {
    if (_done || !mounted) return;
    _done = true;
    Navigator.of(context).pop(result);
  }

  void _open(MethodChannel web) => unawaited(
    web
        .invokeMethod<void>('open', '${widget.signIn.url}')
        .catchError((Object error) => _end({'error': 'network: $error'})),
  );

  void _onEvent(String name, String? value) {
    switch (name) {
      case 'callback' when value != null:
        _end({'url': value});
      case 'failed':
        _end({'error': 'network: ${value ?? 'the page stopped'}'});
      case 'address':
        final host = Uri.tryParse(value ?? '')?.host ?? '';
        if (host.isNotEmpty && host != _host) setState(() => _host = host);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: l10n.dialogClose,
          onPressed: () => _end(const {'error': 'closed'}),
          icon: const Icon(Icons.close),
        ),
        title: Text(_host, overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.gapXl,
                vertical: tokens.gapSm,
              ),
              child: Text(
                l10n.extensionSignInAbout(widget.extension.displayName),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Expanded(
              child: ExtensionWebView(
                callback: widget.signIn.callback,
                onReady: _open,
                onEvent: _onEvent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
