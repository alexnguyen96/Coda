import 'package:mornye/services/player_page/page_rules.dart';

/// What a service wants of the listener on its page before it plays, such as
/// a sign-in. Comes as the details of the error that stopped it.
class PlayerVisit {
  const PlayerVisit({
    required this.address,
    required this.rules,
    required this.about,
    required this.done,
    this.skip,
  });

  final Uri address;
  final PageRules rules;

  /// Said above the page.
  final String about;

  /// Whether the page has what it wants.
  final Future<bool> Function() done;

  /// Goes on without it; null where that does not help.
  final void Function()? skip;
}
