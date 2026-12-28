import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/utils/desktop_platform.dart';

/// The style a test without one gets: what Mornye started in before Coda.
/// Most of the suite looks after those styles, and names none. Tests of Coda
/// ask for it, see `support/coda_app.dart`.
AppThemeStyle originalDefaultStyle() =>
    isDesktopPlatform && defaultTargetPlatform == TargetPlatform.macOS
    ? AppThemeStyle.mornye
    : AppThemeStyle.material;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  debugDefaultAppThemeStyle = originalDefaultStyle;
  await testMain();
}
