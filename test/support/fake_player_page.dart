import 'dart:async';

import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/player_page/player_page.dart';

/// The page of a service, which does what a test says.
class FakePlayerPage implements PlayerPage {
  final done = <String>[];

  /// The names of the cookies it has.
  final known = <String>{};
  final _news = StreamController<PageNews>.broadcast(sync: true);

  /// Answers a script, and hears that a page was opened.
  String? Function(String script)? answer;
  void Function(Uri address)? opened;
  PageRules rules = const PageRules(account: '');

  @override
  bool offered = true;

  @override
  Stream<PageNews> get news => _news.stream;

  void tell(PageEvent event, [String about = '']) => hear(event, about);

  @override
  void hear(PageEvent event, String about) =>
      _news.add((event: event, about: about));

  @override
  Future<void> open(Uri address, {required PageRules rules}) async {
    this.rules = rules;
    done.add('open ${address.host}');
    opened?.call(address);
  }

  @override
  Future<void> close() async => done.add('close');

  @override
  Future<void> mute(bool on) async => done.add('mute $on');

  @override
  Future<String?> run(String script) async => answer?.call(script);

  @override
  Future<bool> hasCookie(String account, Uri site, String name) async =>
      known.contains(name);

  @override
  Future<String?> cookies(String account, Uri site) async =>
      known.isEmpty ? null : known.map((name) => '$name=its value').join('; ');

  @override
  Future<void> forget(String account, List<Uri> sites) async {
    known.clear();
    done.add('forget');
  }
}
