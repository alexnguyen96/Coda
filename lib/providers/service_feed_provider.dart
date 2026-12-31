import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/service_feed.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/home_context_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/service_song_provider.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('ServiceFeed');

/// The linked services that show the person a page of their own.
final feedServicesProvider = Provider<List<LibraryService>>(
  (ref) => [
    for (final service in ref.watch(linkedServicesProvider))
      // An app of the person's own at Spotify only gets the library.
      if (service != LibraryService.spotify ||
          ref.watch(
            serviceLibraryProvider(service).select((s) => s.playsSongs),
          ))
        service,
  ],
);

/// The pages a service has.
List<ServicePage> servicePagesOf(LibraryService service) => switch (service) {
  LibraryService.spotify => ServicePage.values,
  LibraryService.appleMusic => const [
    ServicePage.home,
    ServicePage.recent,
    ServicePage.most,
  ],
  LibraryService.youtubeMusic => const [ServicePage.home, ServicePage.recent],
};

/// A page of a service, narrowed to a topic of it; '' for all.
typedef ServiceFeedKey = ({
  LibraryService service,
  ServicePage page,
  String topic,
});

/// A page as far as it is read.
@immutable
class ServiceFeedState {
  const ServiceFeedState(this.feed, {this.more = false, this.problem});

  final ServiceFeed feed;

  /// Whether what follows is on its way.
  final bool more;

  /// Why the last request failed, while [feed] is what came before.
  final ServiceProblem? problem;
}

final serviceFeedProvider = AsyncNotifierProvider.autoDispose
    .family<ServiceFeedNotifier, ServiceFeedState, ServiceFeedKey>(
      ServiceFeedNotifier.new,
      retry: (_, _) => null,
    );

class ServiceFeedNotifier extends AsyncNotifier<ServiceFeedState> {
  ServiceFeedNotifier(this.of);

  final ServiceFeedKey of;

  /// How old a Home may be that is shown again.
  static const _fresh = Duration(hours: 1);

  /// Moves on when the page is read anew, so that an answer to the page
  /// before is dropped.
  int _turn = 0;
  DateTime? _readAt;

  /// The one page there is something to show of before the service answers.
  bool get _isHome => of.page == ServicePage.home && of.topic.isEmpty;

  @override
  Future<ServiceFeedState> build() async {
    final account = serviceLibraryProvider(of.service);
    // Another person has other pages.
    ref.watch(account.select((state) => state.user));
    _turn++;
    if (_isHome) {
      ref.listen(homeOfflineProvider, (before, now) {
        if (before?.value == true && now.value == false) {
          unawaited(refresh(ifOld: true));
        }
      });
      final kept = await ref
          .read(serviceAccountStoreProvider)
          .readHome(of.service);
      if (kept != null && ref.mounted) {
        _readAt = kept.at;
        unawaited(Future(() => refresh(ifOld: true)));
        return ServiceFeedState(kept.feed);
      }
    }
    return ServiceFeedState(await _start());
  }

  Future<ServiceFeed> _read({String? rest}) => ref
      .read(serviceLibraryProvider(of.service).notifier)
      .talk(
        (client) => switch (client.feeds) {
          final ServiceFeeds feeds => feeds.read(
            of.page,
            topic: of.topic.isEmpty ? null : of.topic,
            rest: rest,
          ),
          null => throw const ServiceException(ServiceProblem.refused),
        },
      );

  Future<ServiceFeed> _start() async {
    String? user() => ref.read(serviceLibraryProvider(of.service)).user;
    final person = user();
    final feed = await _read();
    // The page of someone who has signed out since is not kept.
    if (!ref.mounted || user() != person) return feed;
    final now = _readAt = DateTime.now();
    if (_isHome) {
      final store = ref.read(serviceAccountStoreProvider);
      unawaited(
        store.writeHome(of.service, (at: now, feed: feed)).catchError((
          Object error,
        ) {
          _log.w('Could not keep a page: ${error.runtimeType}');
        }),
      );
    }
    return feed;
  }

  /// Reads the page anew; what is there stays until then.
  Future<void> refresh({bool ifOld = false}) async {
    if (!ref.mounted) return;
    final last = _readAt;
    if (ifOld && last != null && DateTime.now().difference(last) < _fresh) {
      return;
    }
    final turn = ++_turn;
    final before = state.value;
    if (before == null) state = const AsyncLoading();
    final next = await AsyncValue.guard(_start);
    if (turn != _turn || !ref.mounted) return;
    state = switch (next) {
      AsyncData(:final value) => AsyncData(ServiceFeedState(value)),
      AsyncError(:final error, :final stackTrace) =>
        before == null
            ? AsyncError(error, stackTrace)
            : AsyncData(
                ServiceFeedState(before.feed, problem: _problemOf(error)),
              ),
      _ => state,
    };
  }

  /// Reads what follows, if there is more.
  Future<void> more() async {
    final before = state.value;
    if (before == null || before.more || before.feed.rest == null) return;
    final turn = _turn;
    state = AsyncData(ServiceFeedState(before.feed, more: true));
    final next = await AsyncValue.guard(() => _read(rest: before.feed.rest));
    if (turn != _turn || !ref.mounted) return;
    state = AsyncData(switch (next) {
      AsyncData(:final value) => ServiceFeedState(
        before.feed.followedBy(value),
      ),
      _ => ServiceFeedState(before.feed, problem: _problemOf(next.error)),
    });
  }

  static ServiceProblem _problemOf(Object? error) =>
      error is ServiceException ? error.problem : ServiceProblem.unexpected;
}

typedef HomeServiceShelf = ({LibraryService service, ServiceShelf shelf});

/// The first shelves of each linked service, for Coda's own Home. A service
/// that takes long comes later than the others.
final homeServiceShelvesProvider =
    Provider.autoDispose<AsyncValue<List<HomeServiceShelf>>>((ref) {
      final services = ref.watch(feedServicesProvider);
      final pages = [
        for (final service in services)
          (
            service,
            ref.watch(
              serviceFeedProvider((
                service: service,
                page: ServicePage.home,
                topic: '',
              )),
            ),
          ),
      ];
      if (pages.isNotEmpty && pages.every((page) => page.$2.isLoading)) {
        return const AsyncLoading();
      }
      final each = services.length == 1 ? 3 : 2;
      return AsyncData([
        for (final (service, page) in pages)
          for (final shelf
              in (page.value?.feed.shelves ?? const <ServiceShelf>[]).take(
                each,
              ))
            (service: service, shelf: shelf),
      ]);
    });
