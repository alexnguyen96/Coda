import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/extension_surface_actions.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/theme/app_tokens.dart';
import 'package:mornye/utils/extension_page_document.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/utils/nav_bar_inset.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/error_card.dart';
import 'package:mornye/widgets/extension_web_view.dart';

final _log = AppLogger('ExtensionPage');

/// The page an extension brings along, in a web view that goes nowhere else.
class ExtensionPageScreen extends ConsumerStatefulWidget {
  const ExtensionPageScreen({super.key, required this.extension});

  final Extension extension;

  @override
  ConsumerState<ExtensionPageScreen> createState() =>
      _ExtensionPageScreenState();
}

class _ExtensionPageScreenState extends ConsumerState<ExtensionPageScreen> {
  /// The longest message a page can send, and how many can wait.
  static const _longest = 64 * 1024, _most = 20;

  MethodChannel? _web;
  String? _html;
  String _title = '';
  String? _error;
  StreamSubscription<ExtensionPagePost>? _posts;
  final _messages = <Object?>[];
  bool _busy = false;

  String get _id => widget.extension.id;

  @override
  void initState() {
    super.initState();
    _posts = ref.read(extensionPagePostsProvider).stream.listen((post) {
      if (post.extensionId == _id) _call('tell', jsonEncode(post.data));
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_posts?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    try {
      final page = await ref.read(askExtensionProvider)(_id, 'page', const []);
      if (!mounted) return;
      final (html, title) = switch (page) {
        final String html => (html, ''),
        {'html': final String html} => (html, page['title']),
        _ => ('', ''),
      };
      if (html.isEmpty) {
        setState(() => _error = context.l10n.extensionPageFailed);
        return;
      }
      setState(() {
        _html = html;
        _title = title is String ? title.trim() : '';
      });
      _show();
    } catch (error) {
      _log.w('$_id gave no page: $error');
      if (mounted) setState(() => _error = '$error');
    }
  }

  void _show() {
    final html = _html;
    if (html == null || _web == null) return;
    final theme = Theme.of(context), scheme = theme.colorScheme;
    _call(
      'show',
      extensionPageDocument(
        html: html,
        hosts: widget.extension.networkHosts,
        language: Localizations.localeOf(context).toLanguageTag(),
        dark: theme.brightness == Brightness.dark,
        colors: {
          'background': theme.scaffoldBackgroundColor,
          'surface': scheme.surfaceContainerHigh,
          'text': scheme.onSurface,
          'secondary': scheme.onSurfaceVariant,
          'accent': scheme.primary,
          'on-accent': scheme.onPrimary,
        },
      ),
    );
  }

  void _call(String method, String argument) {
    final web = _web;
    if (web == null) return;
    unawaited(
      web.invokeMethod<void>(method, argument).catchError((Object error) {
        _log.w('The page of $_id failed: $error');
        if (mounted) _fail();
      }),
    );
  }

  void _fail() => setState(() {
    _web = null;
    _error = context.l10n.extensionPageFailed;
  });

  void _onEvent(String name, String? value) {
    if (name == 'failed') return _fail();
    if (name != 'message' || value == null || value.length > _longest) return;
    if (_messages.length >= _most) return;
    try {
      _messages.add(jsonDecode(value));
    } on FormatException {
      return;
    }
    if (!_busy) unawaited(_deliver());
  }

  /// One message after the other, as the page sent them.
  Future<void> _deliver() async {
    _busy = true;
    try {
      while (_messages.isNotEmpty && mounted) {
        final message = _messages.removeAt(0);
        try {
          final reply = ExtensionReply.parse(
            await ref.read(askExtensionProvider)(_id, 'message', [message]),
            extensionId: _id,
          );
          if (!mounted) return;
          await applyExtensionReply(context, ref, widget.extension, reply);
        } catch (error) {
          _log.w('$_id failed on a message of its page: $error');
        }
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_title.isEmpty ? widget.extension.displayName : _title),
    ),
    body: Padding(
      padding: EdgeInsets.only(bottom: context.navBarBottomInset),
      child: switch (_error) {
        final error? => Center(
          child: Padding(
            padding: EdgeInsets.all(context.tokens.gapXl),
            child: ErrorCard(
              error: error,
              colorScheme: Theme.of(context).colorScheme,
              onRetry: () => unawaited(_load()),
            ),
          ),
        ),
        _ when _html == null => const Center(child: AppLoadingIndicator()),
        _ => ExtensionWebView(
          onReady: (channel) {
            _web = channel;
            _show();
          },
          onEvent: _onEvent,
        ),
      },
    ),
  );
}
