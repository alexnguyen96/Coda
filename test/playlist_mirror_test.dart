import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/service_library/playlist_mirror.dart';

/// Carries a plan out on [current], as the Library does.
List<String> _apply({
  List<String> before = const [],
  required List<String> incoming,
  List<String> current = const [],
}) {
  final plan = PlaylistMirror(
    before: before,
    incoming: incoming,
    current: current,
  );
  var songs = [
    for (final key in current)
      if (!plan.remove.contains(key)) key,
  ];
  if (plan.adds) {
    songs = [
      ...songs,
      for (final key in incoming)
        if (!songs.contains(key) && !plan.unwanted.contains(key)) key,
    ];
  }
  return plan.order(songs.toSet()) ?? songs;
}

void main() {
  test('the first time brings every song in order', () {
    expect(_apply(incoming: ['a', 'b', 'c']), ['a', 'b', 'c']);
  });

  test('songs come and go with the service', () {
    expect(
      _apply(
        before: ['a', 'b', 'c'],
        incoming: ['d', 'a', 'c'],
        current: ['a', 'b', 'c'],
      ),
      ['d', 'a', 'c'],
    );
  });

  test('a song added here stays, after those of the service', () {
    expect(
      _apply(
        before: ['a', 'b'],
        incoming: ['a', 'c'],
        current: ['a', 'mine', 'b'],
      ),
      ['a', 'c', 'mine'],
    );
  });

  test('a song taken out here stays out', () {
    expect(
      _apply(
        before: ['a', 'b', 'c'],
        incoming: ['a', 'b', 'c', 'd'],
        current: ['a', 'c'],
      ),
      ['a', 'c', 'd'],
    );
  });

  test('an order set here stays, with new songs at the end', () {
    expect(
      _apply(
        before: ['a', 'b', 'c'],
        incoming: ['d', 'a', 'b', 'c'],
        current: ['c', 'a', 'b'],
      ),
      ['c', 'a', 'b', 'd'],
    );
  });

  test('a song added here that the service has now too is there once', () {
    expect(_apply(before: ['a'], incoming: ['a', 'b'], current: ['b', 'a']), [
      'a',
      'b',
    ]);
  });

  test('a playlist found without a record of it takes on the service', () {
    // As after a backup was restored: nothing tells whose song x is.
    expect(_apply(incoming: ['a', 'b'], current: ['b', 'x']), ['a', 'b', 'x']);
  });
}
