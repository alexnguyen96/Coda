import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mornye/services/weekly_releases.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tells of the albums and singles that came out since the last look, after
/// startup, on returning to the app and every [interval] while it stays open.
class ReleaseNotices {
  ReleaseNotices({
    required Future<WeeklyReleaseFeed?> Function({required bool again}) find,
    required bool Function() wanted,
    required Future<void> Function(List<WeeklyRelease> releases) notify,
    Future<SharedPreferences> Function()? preferences,
    DateTime Function()? clock,
    this.interval = const Duration(hours: 6),
  }) : _find = find,
       _wanted = wanted,
       _notify = notify,
       _preferences = preferences ?? SharedPreferences.getInstance,
       _clock = clock ?? DateTime.now;

  /// The releases of the followed artists; null while there are none to
  /// follow. `again` asks for more than the app already holds.
  final Future<WeeklyReleaseFeed?> Function({required bool again}) _find;
  final bool Function() _wanted;
  final Future<void> Function(List<WeeklyRelease>) _notify;
  final Future<SharedPreferences> Function() _preferences;
  final DateTime Function() _clock;
  final Duration interval;

  /// How many days back a release still counts as new. An app that was closed
  /// for longer looks back to its last check, at most [_longestLook] days.
  static const _look = 7;
  static const _longestLook = 30;
  static const _remembered = 1000;

  static const _seenKey = 'release_notices_seen_v1';
  static const _checkedKey = 'release_notices_checked_v1';

  DateTime? _lastCheckAt;
  Future<void>? _running;
  Timer? _next;
  bool _disposed = false;

  Future<void> checkAfterStartup() =>
      _lastCheckAt == null ? _check() : _running ?? Future<void>.value();

  Future<void> checkOnResume() {
    final last = _lastCheckAt;
    if (last == null || _clock().difference(last) < interval) {
      return _running ?? Future<void>.value();
    }
    return _check();
  }

  void dispose() {
    _disposed = true;
    _next?.cancel();
  }

  Future<void> _check() {
    if (_running case final running?) return running;
    if (_disposed) return Future<void>.value();
    final again = _lastCheckAt != null;
    _lastCheckAt = _clock();
    _next?.cancel();
    _next = Timer(interval, () => unawaited(_check()));
    return _running = _run(again: again).whenComplete(() => _running = null);
  }

  Future<void> _run({required bool again}) async {
    try {
      final prefs = await _preferences();
      if (!_wanted()) {
        // Turned on later, it starts from that day.
        await prefs.remove(_seenKey);
        await prefs.remove(_checkedKey);
        return;
      }
      final feed = await _find(again: again);
      if (feed == null || _disposed) return;
      // Nobody could be reached, so this look says nothing.
      if (feed.releases.isEmpty && feed.unavailableArtists.isNotEmpty) return;

      final now = _clock();
      final recent = feed.inPeriod(now, _longestLook);
      final before = prefs.getStringList(_seenKey);
      final checked = DateTime.tryParse(prefs.getString(_checkedKey) ?? '');
      await prefs.setStringList(
        _seenKey,
        {
          for (final release in recent) _name(release),
          ...?before,
        }.take(_remembered).toList(),
      );
      await prefs.setString(_checkedKey, now.toIso8601String());
      // The first look only learns what is already out.
      if (before == null || checked == null || !_wanted()) return;

      final away = now.difference(checked).inDays + 1;
      final told = before.toSet();
      final fresh = [
        for (final release in feed.inPeriod(
          now,
          away.clamp(_look, _longestLook),
        ))
          if (told.add(_name(release))) release,
      ];
      if (fresh.isNotEmpty) await _notify(fresh);
    } catch (error) {
      debugPrint('Looking for new releases failed: $error');
    }
  }

  /// Stays the same when another extension finds the release, or when it is
  /// out both as an explicit and a clean version.
  static String _name(WeeklyRelease release) =>
      '${release.artist.trim()}\n${release.name.trim()}'.toLowerCase();
}
