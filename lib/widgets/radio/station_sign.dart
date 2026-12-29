import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons, IconData;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/utils/love_controls.dart';

/// The sign on the button that keeps a station: [add], and [added] once it is
/// [kept]. A look without hearts has the star of the dial everywhere.
IconData stationSign({
  required bool kept,
  required IconData add,
  required IconData added,
}) => switch ((LoveControls.shown, kept)) {
  (true, false) => add,
  (true, true) => added,
  (false, false) => CupertinoIcons.star,
  (false, true) => CupertinoIcons.star_fill,
};

/// How to keep a station, for a page that has none yet.
String keepStationHint(AppLocalizations l10n) => LoveControls.shown
    ? l10n.radioYourStationsEmptyMessage
    : l10n.radioYourStationsStarMessage;
