import 'package:flutter/foundation.dart';

/// What brings a playlist of the Library in line with the one it follows at
/// a service, without undoing what the person did to it here.
@immutable
class PlaylistMirror {
  const PlaylistMirror._({
    required this.remove,
    required this.adds,
    required this.unwanted,
    required List<String> incoming,
    required List<String> own,
    required bool keepsOrder,
  }) : _incoming = incoming,
       _own = own,
       _keepsOrder = keepsOrder;

  /// Plans from the songs the service listed [before], those it lists now
  /// ([incoming]) and those the Library has ([current]), each in order and
  /// by entry key.
  factory PlaylistMirror({
    required List<String> before,
    required List<String> incoming,
    required List<String> current,
  }) {
    final old = before.toSet(), next = incoming.toSet();
    final here = current.toSet();
    final known = [
      for (final key in current)
        if (old.contains(key)) key,
    ];
    final expected = [
      for (final key in before)
        if (here.contains(key)) key,
    ];
    return PlaylistMirror._(
      remove: {
        for (final key in known)
          if (!next.contains(key)) key,
      },
      adds: next.any((key) => !old.contains(key) && !here.contains(key)),
      unwanted: {
        for (final key in next)
          if (old.contains(key) && !here.contains(key)) key,
      },
      incoming: incoming,
      own: [
        for (final key in current)
          if (!old.contains(key) && !next.contains(key)) key,
      ],
      keepsOrder: listEquals(known, expected),
    );
  }

  /// Songs that are gone at the service.
  final Set<String> remove;

  /// Whether the service has songs that are new.
  final bool adds;

  /// Songs the person took out here, which stay out.
  final Set<String> unwanted;

  final List<String> _incoming;

  /// Songs the person put in here.
  final List<String> _own;
  final bool _keepsOrder;

  /// The order to give the songs the playlist has [now], or null when the
  /// person has set one: the service's, with the person's own songs last.
  List<String>? order(Set<String> now) => !_keepsOrder
      ? null
      : [
          for (final key in _incoming)
            if (now.contains(key)) key,
          for (final key in _own)
            if (now.contains(key)) key,
        ];
}
