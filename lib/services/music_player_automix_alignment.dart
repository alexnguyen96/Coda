part of 'music_player_service.dart';

/// Keeps the decks of a mix together. Two players share no clock, so their
/// positions are read, compared and corrected.
extension _AutoMixAlignment on _MusicAutoMix {
  /// Keeps the silent effect deck within [tolerance] of the live song. Two
  /// players cannot share a clock, so a corrected seek is checked again.
  Future<bool> _alignEffect(
    PlaybackDeck effect,
    PlaybackDeck live,
    AutoMixPlan plan,
    int generation, {
    Duration tolerance = const Duration(milliseconds: 50),
  }) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final readClock = autoMixStopwatch()..start();
      final effectPosition = await effect.getCurrentPosition();
      final livePosition = await live.getCurrentPosition();
      if (!_current(generation)) return false;
      if (effectPosition == null || livePosition == null) return false;
      // Both decoders keep playing while their native position replies are
      // in flight. Close readings can still refer to different instants.
      final uncertainty = _songTime(readClock.elapsed);
      if (uncertainty >= tolerance) return false;
      final target = livePosition - plan.start;
      if (target.isNegative) return false;
      if ((target - effectPosition).abs() + uncertainty <= tolerance) {
        return true;
      }
      await effect.seek(target);
      if (!_current(generation)) return false;
      if (await _waitForProgress(effect, target, generation) == null) {
        return false;
      }
    }
    return false;
  }

  /// Puts the silent incoming deck on the outgoing song's beat grid. It was
  /// cued on its first beat, but the start timer, platform calls and decoder
  /// startup delay it by an unknown amount, and at 150 BPM 100 ms is already
  /// a quarter beat. A seek takes time as well, so each retry leads the target
  /// by the lag the previous seek left behind. Returns null when the deck
  /// stops advancing or the transition is no longer current.
  Future<({Duration position, bool aligned})?> _alignIncoming(
    PlaybackDeck incoming,
    PlaybackDeck outgoing,
    AutoMixPlan plan,
    Duration position,
    int generation, {
    Duration tolerance = const Duration(milliseconds: 20),
  }) async {
    var current = position;
    var lead = Duration.zero;
    // Per try: the error, how long the three reads took and the seek's wait.
    final errors = <int>[], reads = <int>[], seeks = <int>[];
    String trace() =>
        'tries=${errors.join('/')}ms, reads=${reads.join('/')}ms, '
        'seeks=${seeks.join('/')}ms, '
        'engines=${_MusicAutoMix._engineName(outgoing)}->'
        '${_MusicAutoMix._engineName(incoming)}';
    for (var attempt = 0; attempt <= 3; attempt++) {
      final before = await outgoing.getCurrentPosition();
      final incomingPosition = await incoming.getCurrentPosition();
      final after = await outgoing.getCurrentPosition();
      if (!_current(generation)) return null;
      if (before == null || incomingPosition == null || after == null) {
        _log.w('AutoMix alignment got no position (${trace()})');
        return (position: current, aligned: false);
      }
      reads.add((after - before).inMilliseconds);
      if (after < before ||
          after - before > _songTime(const Duration(milliseconds: 80))) {
        _log.w('AutoMix alignment reads were too slow (${trace()})');
        return (position: incomingPosition, aligned: false);
      }
      // The incoming reading falls between the two outgoing readings.
      final elapsed = (before + after) ~/ 2 - plan.start;
      final target = plan.incomingStart + elapsed * plan.rate;
      final error = target - incomingPosition;
      errors.add(error.inMilliseconds);
      if (error.abs() <= tolerance) {
        _log.d(
          'AutoMix alignment verified: error=${error.inMilliseconds}ms '
          '(${trace()})',
        );
        return (position: incomingPosition, aligned: true);
      }
      if (attempt == 3) {
        _log.w(
          'AutoMix alignment exceeded tolerance: '
          'error=${error.inMilliseconds}ms (${trace()})',
        );
        return (position: incomingPosition, aligned: false);
      }
      // The first error is startup delay; later ones are what a seek lost.
      if (attempt > 0) lead += error;
      var destination = target + lead;
      if (destination.isNegative) destination = Duration.zero;
      final seekClock = autoMixStopwatch()..start();
      await incoming.seek(destination);
      if (!_current(generation)) return null;
      final progressed = await _waitForProgress(
        incoming,
        destination,
        generation,
      );
      if (progressed == null) return null;
      seeks.add(seekClock.elapsedMilliseconds);
      current = progressed;
    }
    return (position: current, aligned: false);
  }

  Future<double?> _phaseError(
    PlaybackDeck incoming,
    PlaybackDeck outgoing,
    AutoMixPlan plan, {
    Duration outgoingOffset = Duration.zero,
  }) async {
    try {
      final before = await outgoing.getCurrentPosition();
      final next = await incoming.getCurrentPosition();
      final after = await outgoing.getCurrentPosition();
      if (before == null ||
          next == null ||
          after == null ||
          after < before ||
          after - before > _songTime(const Duration(milliseconds: 80))) {
        return null;
      }
      final expected =
          plan.incomingStart +
          ((before + after) ~/ 2 + outgoingOffset - plan.start) * plan.rate;
      return (next - expected).inMicroseconds / 1e6;
    } catch (_) {
      // A missing position report must not interrupt either audible deck.
      return null;
    }
  }

  Future<Duration?> _waitForProgress(
    PlaybackDeck deck,
    Duration initialPosition,
    int generation,
  ) async {
    final clock = autoMixStopwatch()..start();
    while (_current(generation) && clock.elapsed < const Duration(seconds: 2)) {
      final position = await deck.getCurrentPosition();
      if (position != null &&
          position - initialPosition >= const Duration(milliseconds: 20)) {
        return position;
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    return null;
  }
}
