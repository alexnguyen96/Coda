import 'package:flutter/painting.dart';

/// The corners of buttons, fields, cards and covers.
///
/// Mornye and Material round each site to its own radius. Coda has the small
/// corners of iOS 9 on whatever is pressed, typed in or set apart, and none
/// on a cover, except for the featured tiles of Home. The sites ask here, so
/// that none has to know the style. People stay in circles: a site that draws
/// one does not ask.
abstract final class Corners {
  /// Set by the theme at the root of the app, and nowhere else.
  static bool small = false;

  /// Coda's buttons, chips and fields.
  static const double control = 6;

  /// Coda's cards.
  static const double card = 10;

  /// Coda's dialogs, menus and sheets.
  static const double panel = 13;

  /// Up to a control's own corners as they are; a chip or a button drawn as
  /// a pill takes a control's, and a card its own.
  static double _own(double radius) => !small || radius <= control
      ? radius
      : radius >= 16 && radius <= 36
      ? card
      : control;

  static Radius radius(double radius) => Radius.circular(_own(radius));

  static BorderRadius circular(double radius) =>
      BorderRadius.circular(_own(radius));

  /// A picture's corners.
  static Radius coverRadius(double radius) =>
      small ? Radius.zero : Radius.circular(radius);

  static BorderRadius cover(double radius) =>
      small ? BorderRadius.zero : BorderRadius.circular(radius);

  /// The corners of a featured tile of Home, as large as Apple Music's own.
  static double tile(double radius) => small ? 9 : radius;

  /// A pill, or a control.
  static OutlinedBorder stadium({BorderSide side = BorderSide.none}) => small
      ? RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(control),
          side: side,
        )
      : StadiumBorder(side: side);
}
