import 'dart:async';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/theme/cover_palette.dart';

/// The mean color of the lower half of the cover that plays, which Coda's
/// player and status bar are washed in. The last song's color stays until
/// the next one is read, so a change of song moves from one to the other.
/// Null without a cover, or for one that could not be read.
final codaCoverColorProvider = NotifierProvider<CodaCoverColor, Color?>(
  CodaCoverColor.new,
);

class CodaCoverColor extends Notifier<Color?> {
  String? _reading;

  @override
  Color? build() {
    ref.listen(
      currentMediaItemProvider.select((item) => item.value?.artUri?.toString()),
      (_, source) => unawaited(_read(source)),
      fireImmediately: false,
    );
    final source = ref.read(currentMediaItemProvider).value?.artUri?.toString();
    if (source != null && source.isNotEmpty) {
      final known = CoverPalette.peekLowerColor(source);
      if (known != null) {
        _reading = source;
        return known;
      }
      scheduleMicrotask(() => _read(source));
    }
    return null;
  }

  Future<void> _read(String? source) async {
    if (!ref.mounted) return;
    _reading = source;
    if (source == null || source.isEmpty) {
      state = null;
      return;
    }
    final color = await CoverPalette.resolveLowerColor(source);
    if (ref.mounted && _reading == source) state = color;
  }
}
