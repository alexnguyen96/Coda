import 'package:mornye/models/service_feed.dart';

/// Reads what a service shows a person besides their library: what it picked
/// for them, and what they played. Podcasts and audiobooks are left out.
abstract interface class ServiceFeeds {
  /// The start of [page], narrowed to [topic], one of [ServiceFeed.topics].
  /// With [rest], as [ServiceFeed.rest] gave it, what follows instead.
  Future<ServiceFeed> read(ServicePage page, {String? topic, String? rest});
}
