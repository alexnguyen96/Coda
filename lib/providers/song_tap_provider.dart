import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/utils/desktop_platform.dart';

/// Whether songs found online can play over the internet: on phones and
/// tablets, in the built-in player. Another app cannot open them, and a
/// computer only downloads.
final songsStreamProvider = Provider<bool>(
  (ref) =>
      !isDesktopPlatform &&
      ref.watch(settingsProvider.select((s) => s.usesBuiltInPlayer)),
);

/// Whether a tap on such a song plays it ([AppSettings.songTapMode]), with a
/// button beside it that downloads it. Otherwise the tap downloads and the
/// button plays, where [songsStreamProvider] allows it.
final songTapStreamsProvider = Provider<bool>(
  (ref) =>
      ref.watch(songsStreamProvider) &&
      ref.watch(
        settingsProvider.select(
          (s) => s.songTapMode == AppSettings.songTapStream,
        ),
      ),
);
