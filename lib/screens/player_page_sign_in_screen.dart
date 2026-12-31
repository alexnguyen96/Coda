import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/services/player_page/player_page.dart';
import 'package:mornye/services/player_page/player_visit.dart';
import 'package:mornye/theme/app_tokens.dart';

/// Shows the web player of a service for the listener to sign in on. Ends
/// with true once the [visit] says so, or was skipped.
class PlayerPageSignInScreen extends StatefulWidget {
  const PlayerPageSignInScreen({
    super.key,
    required this.visit,
    this.page,
    this.view,
  });

  /// Shows it over everything else. True once [visit] is done.
  static Future<bool> show(BuildContext context, PlayerVisit visit) async =>
      await Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => PlayerPageSignInScreen(visit: visit),
        ),
      ) ??
      false;

  final PlayerVisit visit;
  final PlayerPage? page;

  /// Takes the place of the native view in a test.
  final Widget? view;

  @override
  State<PlayerPageSignInScreen> createState() => _PlayerPageSignInScreenState();
}

class _PlayerPageSignInScreenState extends State<PlayerPageSignInScreen> {
  late final PlayerPage _page = widget.page ?? PlayerPage.instance;
  late final StreamSubscription<PageNews> _news;
  late final Timer _watch;
  late String _host = widget.visit.address.host;
  bool _failed = false, _done = false;

  @override
  void initState() {
    super.initState();
    _news = _page.news.listen(_onNews);
    // A page can finish without going anywhere.
    _watch = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_look()),
    );
    unawaited(_open());
  }

  @override
  void dispose() {
    _watch.cancel();
    unawaited(_news.cancel());
    // Nothing plays from it yet.
    if (!_done) unawaited(_page.close().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => _failed = false);
    try {
      await _page.open(widget.visit.address, rules: widget.visit.rules);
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
    final done = await widget.visit.done();
    if (done) _leave();
  }

  void _leave() {
    if (_done || !mounted) return;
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
        actions: [
          if (widget.visit.skip case final skip?)
            TextButton(
              onPressed: () {
                skip();
                _leave();
              },
              child: Text(l10n.webPlayerAsGuest),
            ),
        ],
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
                widget.visit.about,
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
