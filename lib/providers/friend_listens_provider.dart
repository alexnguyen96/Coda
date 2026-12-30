import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/friend_listen.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/song_accounts_provider.dart';
import 'package:mornye/services/service_library/spotify_library_client.dart';

/// Asks the linked account what the people it follows played. Null while
/// none is linked that tells.
final friendListensSourceProvider =
    Provider<Future<List<FriendListen>> Function()?>((ref) {
      final linked = ref.watch(
        serviceLibraryProvider(
          LibraryService.spotify,
        ).select((state) => state.connected && state.playsSongs),
      );
      if (!linked) return null;
      final container = ref.container;
      return () => talkToSpotify(container, (client) => client.friends());
    });

/// How old the list may grow while the app is open.
const _fresh = Duration(minutes: 5);

/// What the people the listener follows played last, the newest first. Read
/// again every few minutes for as long as somebody looks and the app is open.
final friendListensProvider = FutureProvider.autoDispose<List<FriendListen>>((
  ref,
) async {
  final read = ref.watch(friendListensSourceProvider);
  if (read == null) return const [];
  // Behind other apps no time passes for the timer that anyone would see.
  Timer? next;
  final started = DateTime.now();
  void wait() {
    next?.cancel();
    final left = _fresh - DateTime.now().difference(started);
    next = Timer(left.isNegative ? Duration.zero : left, ref.invalidateSelf);
  }

  final lifecycle = AppLifecycleListener(
    onHide: () => next?.cancel(),
    onShow: wait,
  );
  ref.onDispose(() {
    next?.cancel();
    lifecycle.dispose();
  });
  wait();
  // What was there stays after a failure, as the state keeps its value.
  return read();
}, retry: (_, _) => null);
