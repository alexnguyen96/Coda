import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('PlayerPage');

/// What happens to the page.
enum PageEvent {
  /// It went to another address.
  address,

  /// It could not be loaded.
  failed,

  /// It stopped, and has to be opened again.
  gone,

  /// The headphones were unplugged. The page is silent until told otherwise.
  unplugged,
}

typedef PageNews = ({PageEvent event, String about});

/// The web player of a music service, which plays its songs by itself on
/// this phone and out of sight. There is one at a time.
class PlayerPage {
  PlayerPage({
    MethodChannel channel = const MethodChannel(channelName),
    bool? offered,
  }) : _channel = channel,
       offered = offered ?? (Platform.isAndroid || Platform.isIOS) {
    if (this.offered) {
      channel.setMethodCallHandler((call) async {
        final event = PageEvent.values.asNameMap()[call.method];
        final about = call.arguments;
        if (event != null) hear(event, about is String ? about : '');
      });
    }
  }

  static final instance = PlayerPage();

  static const channelName = 'com.zarz.mornye/player_page';

  /// The platform view that shows the page.
  static const viewType = '$channelName/view';

  final MethodChannel _channel;

  /// Whether this device has a web view to play in.
  final bool offered;
  final _news = StreamController<PageNews>.broadcast(sync: true);

  Stream<PageNews> get news => _news.stream;

  @visibleForTesting
  void hear(PageEvent event, String about) {
    if (event == PageEvent.failed || event == PageEvent.gone) {
      _log.w('The page of a service: ${event.name} $about');
    }
    _news.add((event: event, about: about));
  }

  /// Loads [address] by [rules], in the page that is open or in a new one.
  Future<void> open(Uri address, {required PageRules rules}) =>
      _channel.invokeMethod<void>('open', {
        'address': '$address',
        'account': rules.account,
        'blocked': rules.blocked,
        'script': rules.script,
        'sites': rules.sites,
      });

  Future<void> close() => _channel.invokeMethod<void>('close');

  /// Makes the page silent, whatever it plays, or lets it be heard again.
  /// Where the web view cannot be told to, [hushScript] has to be in it.
  Future<void> mute(bool on) async {
    if (await _channel.invokeMethod<bool>('mute', on) ?? false) return;
    await run(hushCall(on));
  }

  /// Runs [script] in the page. Answers with the text it ends on, or null.
  Future<String?> run(String script) =>
      _channel.invokeMethod<String>('run', script);

  /// Whether a page of [account] has a cookie called [name] for [site], by
  /// which a site knows who is signed in.
  Future<bool> hasCookie(String account, Uri site, String name) async =>
      await _channel.invokeMethod<bool>('hasCookie', {
        'account': account,
        'site': '$site',
        'name': name,
      }) ??
      false;

  /// The cookies a page of [account] sends to [site], as `a=1; b=2`: whoever
  /// has them is signed in there. Null when there are none.
  Future<String?> cookies(String account, Uri site) => _channel
      .invokeMethod<String>('cookies', {'account': account, 'site': '$site'});

  /// Closes a page of [account] and forgets who was signed in on its [sites].
  Future<void> forget(String account, List<Uri> sites) =>
      _channel.invokeMethod<void>('forget', {
        'account': account,
        'sites': [for (final site in sites) site.host],
      });
}
