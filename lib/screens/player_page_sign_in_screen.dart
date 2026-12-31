import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/theme/app_tokens.dart';

/// Shows the web player of a service for the listener to sign in on. Ends
/// with true once [signedIn] says so.
class PlayerPageSignInScreen extends StatefulWidget {
  const PlayerPageSignInScreen({
    super.key,
    required this.address,
    required this.about,
    required this.signedIn,
    this.rules = const PageRules(),
    this.page,
    this.view,
  });

  /// Where the service takes a sign-in.
  final Uri address;
  final String about;
  final Future<bool> Function() signedIn;
  final PageRules rules;
  final PlayerPage? page;

  /// Takes the place of the native view in a test.
  final Widget? view;

  @override
  State<PlayerPageSignInScreen> createState() => _PlayerPageSignInScreenState();
}

class _PlayerPageSignInScreenState extends State<PlayerPageSignInScreen> {
  late final PlayerPage _page = widget.page ?? PlayerPage.instance;
  late final StreamSubscription<PageNews> _news;
  late String _host = widget.address.host;
  bool _failed = false, _done = false;

  @override
  void initState() {
    super.initState();
    _news = _page.news.listen(_onNews);
    unawaited(_open());
  }

  @override
  void dispose() {
    unawaited(_news.cancel());
    // Nothing plays from it yet.
    if (!_done) unawaited(_page.close().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => _failed = false);
    try {
      await _page.open(widget.address, rules: widget.rules);
    } on PlatformException {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _onNews(PageNews news) {
    switch (news.event) {
      case PageEvent.address:
        final host = Uri.tryParse(news.about)?.host ?? '';
        if (host.isNotEmpty && host != _host) setState(() => _host = host);
        unawaited(_look());
      case PageEvent.failed || PageEvent.gone:
        setState(() => _failed = true);
      case PageEvent.unplugged:
        break;
    }
  }

  Future<void> _look() async {
    final done = await widget.signedIn();
    if (!done || _done || !mounted) return;
    _done = true;
    Navigator.of(context).pop(true);
  }

  Widget _native() => Platform.isAndroid
      ? const AndroidView(viewType: PlayerPage.viewType)
      : const UiKitView(viewType: PlayerPage.viewType);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: l10n.dialogClose,
          onPressed: () => Navigator.of(context).pop(),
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
                widget.about,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Expanded(
              child: _failed
                  ? Center(
                      child: FilledButton.tonal(
                        onPressed: () => unawaited(_open()),
                        child: Text(l10n.dialogRetry),
                      ),
                    )
                  : widget.view ?? _native(),
            ),
          ],
        ),
      ),
    );
  }
}
