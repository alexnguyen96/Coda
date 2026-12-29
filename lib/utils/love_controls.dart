import 'package:mornye/models/theme_settings.dart';

/// Whether the app offers to love songs and to favor artists.
///
/// Coda does not: no star, heart, menu row or folder for either. What was
/// loved before stays saved, synced and in backups, and the other styles show
/// it again. A radio station keeps its star, the only way to keep a
/// station.
abstract final class LoveControls {
  /// Set from the stored look before anything is drawn and by the theme at
  /// the root of the app, and nowhere else.
  static bool shown = true;

  /// Whether a look has them. Mornye takes Coda's look on [paper].
  static bool inLook(AppThemeStyle style, {required bool paper}) =>
      style != AppThemeStyle.coda && !(paper && style.isCupertino);
}
