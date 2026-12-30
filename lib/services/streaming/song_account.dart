import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';

/// An account the person linked that songs play with, beside the
/// extensions.
abstract interface class SongAccount {
  /// Stands where the id of an extension does, and is never one.
  String get id;
  String get name;

  /// Where [media] streams from, in one of the qualities extensions are
  /// asked for. Throws [SongStreamException].
  Future<SongStream> open(
    PlayableMedia media, {
    required String quality,
    required String requestId,
  });

  /// Gives up the [open] called [requestId].
  Future<void> cancel(String requestId);
}

/// Who is asked for a song, one after the other: the accounts in [before],
/// the extensions [request] names, then the accounts in [after].
class SongStreamRoute {
  const SongStreamRoute({
    this.before = const [],
    this.request,
    this.after = const [],
    required this.quality,
  });

  /// Puts [accounts] beside the extensions [request] asks. They come first,
  /// unless the person [chose] an extension for this song. Those [resting]
  /// are left out while another source can answer, and without [fallback] only
  /// the first source is asked. Null when there is none.
  static SongStreamRoute? of(
    List<SongAccount> accounts, {
    required SongStreamRequest? request,
    required String quality,
    required String? chose,
    required bool fallback,
    required Set<String> resting,
  }) {
    final first = accounts.where((account) => account.id == chose).firstOrNull;
    final order = [
      ?first,
      for (final account in accounts)
        if (!identical(account, first)) account,
    ];
    if (order.isEmpty) {
      return request == null
          ? null
          : SongStreamRoute(request: request, quality: quality);
    }
    if (request != null && first == null && request.providers.first == chose) {
      return SongStreamRoute(
        request: request,
        after: fallback ? order : const [],
        quality: quality,
      );
    }
    if (!fallback) {
      return SongStreamRoute(before: [order.first], quality: quality);
    }
    final ready = [
      for (final account in order)
        if (!resting.contains(account.id)) account,
    ];
    return SongStreamRoute(
      before: ready.isEmpty && request == null ? order : ready,
      request: request,
      quality: quality,
    );
  }

  final List<SongAccount> before;
  final SongStreamRequest? request;
  final List<SongAccount> after;

  /// One an extension offers, or a general name; empty for the best.
  final String quality;

  /// The accounts and extensions, the first asked first.
  List<String> get providers => [
    for (final account in before) account.id,
    ...?request?.providers,
    for (final account in after) account.id,
  ];
}
