import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('SongSources');

/// The extension the person chose for single songs to stream from, by the
/// stream source of each. Every other song follows the usual order.
final songSourcesProvider =
    NotifierProvider<SongSourcesNotifier, Map<String, String>>(
      SongSourcesNotifier.new,
    );

class SongSourcesNotifier extends Notifier<Map<String, String>> {
  static const prefsKey = 'song_stream_sources';
  static const _most = 2000;
  Future<void>? _loading;

  @override
  Map<String, String> build() {
    _loading = _load();
    return const {};
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefsKey);
      if (saved != null && ref.mounted) state = _read(saved);
    } catch (error) {
      _log.w('Ignoring the saved song sources: ${error.runtimeType}');
    }
  }

  static Map<String, String> _read(String saved) => {
    if (jsonDecode(saved) case final Map<String, dynamic> json)
      for (final MapEntry(:key, :value) in json.entries)
        if (value is String && value.isNotEmpty) key: value,
  };

  /// The extension chosen for [song], once the choices are read.
  Future<String?> chosenFor(String song) async {
    await _loading;
    return ref.mounted ? state[song] : null;
  }

  /// Streams [song] from [extension] from now on; null goes back to the
  /// usual order.
  Future<void> choose(String song, String? extension) async {
    await _loading;
    if (!ref.mounted) return;
    final next = {...state}..remove(song);
    if (extension != null) next[song] = extension;
    while (next.length > _most) {
      next.remove(next.keys.first);
    }
    await _keep(next);
  }

  /// Takes over the choices of a backup. A damaged one changes nothing.
  Future<void> restoreFromBackup(String saved) async {
    await _loading;
    if (!ref.mounted) return;
    final Map<String, String> next;
    try {
      next = _read(saved);
    } on FormatException {
      return;
    }
    await _keep(next);
  }

  Future<void> _keep(Map<String, String> next) async {
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, jsonEncode(next));
    } catch (error) {
      _log.w('Could not save the song sources: ${error.runtimeType}');
    }
  }
}
