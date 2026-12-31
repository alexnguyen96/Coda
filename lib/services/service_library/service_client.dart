import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/service_editor.dart';
import 'package:mornye/services/service_library/service_feeds.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/utils/request_pace.dart';

/// Why a service did not answer as hoped.
enum ServiceProblem {
  /// No connection.
  offline,

  /// Reached, but no answer in time.
  slow,

  /// The sign-in no longer counts.
  signedOut,

  /// Signed in, and still not allowed.
  refused,

  /// Signed in, but the service did not say as whom.
  nameless,

  /// Asked too often; it has to rest.
  busy,

  /// An answer that makes no sense.
  unexpected;

  /// Whether it says something about one request only, so that the next may
  /// well work.
  bool get passing => this == slow || this == unexpected;
}

/// Never carries what was sent or answered, as either can hold a token.
class ServiceException implements Exception {
  const ServiceException(this.problem, [this.status]);

  final ServiceProblem problem;
  final int? status;

  @override
  String toString() =>
      'Service request failed (${problem.name}${status == null ? '' : ', $status'})';
}

/// Some rows of a list as they come in, and how long all of it is where the
/// service tells.
typedef ServicePart<T> = ({List<T> rows, int? total});

/// Reads one person's library at a service and writes a playlist to it.
abstract interface class ServiceClient {
  /// The name to show for the account.
  Future<String> account();

  Future<List<ServicePlaylist>> playlists();

  /// How many playlists the service gives the songs of at once without
  /// becoming slower or asking for a break.
  int get sideBySide;

  /// The songs of [playlist] in order, or null when the service keeps them
  /// to itself.
  Future<List<Track>?> playlistTracks(ServicePlaylist playlist);

  /// The saved albums, a part after the other. A service that would take long
  /// over their songs leaves those to [withSongs].
  Stream<ServicePart<ServiceAlbum>> albums();

  /// [albums] with their songs, without those the service fails at.
  Future<List<ServiceAlbum>> withSongs(List<ServiceAlbum> albums);

  Stream<ServicePart<ServiceArtist>> artists();

  /// What the service calls [track], or null when it does not have it.
  Future<List<String?>> find(List<Track> tracks);

  /// Makes a playlist of what [find] found.
  Future<void> createPlaylist(String name, List<String> songs);

  /// Adds to the library itself.
  ServiceWriter get writer;

  /// Changes single things of the library.
  ServiceEditor get editor;

  /// Reads the pages made for the person; null when the sign-in is not for
  /// that.
  ServiceFeeds? get feeds;

  void close();
}

/// The requests all services share: a pause between them, patience when
/// asked to wait, and errors that say what to do.
class ServiceHttp {
  ServiceHttp({
    http.Client? client,
    RequestPace? pace,
    Future<void> Function(Duration time)? wait,
  }) : client = client ?? http.Client(),
       _pace = pace ?? RequestPace(const Duration(milliseconds: 80)),
       _wait = wait ?? Future<void>.delayed;

  final http.Client client;
  final RequestPace _pace;
  final Future<void> Function(Duration time) _wait;

  static const _timeout = Duration(seconds: 30);

  /// The longest a service may ask to wait before it counts as busy.
  static const _patience = Duration(seconds: 90);

  /// How long to leave a busy service alone that does not say.
  static const _rests = [5, 15, 30];

  /// Sends the request made by [build] anew for each try. Answers of a busy
  /// server are tried again, those of one in trouble or without an answer up
  /// to [attempts] times in all; the rest come back.
  Future<http.Response> send(
    http.Request Function() build, {
    int attempts = 4,
  }) async {
    var busy = 0;
    for (var tries = 1; ; tries++) {
      final http.Response response;
      try {
        response = await _pace.run(
          () async => http.Response.fromStream(
            await client.send(build()).timeout(_timeout),
          ).timeout(_timeout),
        );
      } on Object catch (error) {
        if (error is! TimeoutException &&
            error is! IOException &&
            error is! http.ClientException) {
          rethrow;
        }
        final slow = error is TimeoutException;
        // Each wait for an answer is long, and a list can be asked for in
        // smaller parts.
        if (tries < (slow ? math.min(attempts, 3) : 3)) {
          await _wait(Duration(seconds: tries));
          continue;
        }
        throw ServiceException(
          slow ? ServiceProblem.slow : ServiceProblem.offline,
        );
      }
      final status = response.statusCode;
      if (status != 429 && status < 500) return response;
      final asked = int.tryParse(response.headers['retry-after'] ?? '');
      if (status == 429) {
        if (busy >= _rests.length || (asked ?? 0) > _patience.inSeconds) {
          throw ServiceException(ServiceProblem.busy, status);
        }
        await _wait(Duration(seconds: asked ?? _rests[busy]));
        busy++;
        // It has not failed, only asked for time.
        tries--;
        continue;
      }
      final rest = Duration(seconds: asked ?? tries * 2);
      if (tries >= attempts || rest > _patience) {
        throw ServiceException(ServiceProblem.unexpected, status);
      }
      await _wait(rest);
    }
  }

  static Map<String, dynamic> json(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // Reported below, without the text.
    }
    throw ServiceException(ServiceProblem.unexpected, response.statusCode);
  }

  void close() => client.close();
}

/// The maps in [list], skipping the holes services leave in theirs.
Iterable<Map<String, dynamic>> serviceRows(Object? list) =>
    list is List ? list.whereType<Map<String, dynamic>>() : const [];

/// [value] cut to the letters and digits that tell one title from another.
String plainTitle(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'\s*[(\[].*?[)\]]|\s+-\s+.*$'), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Whether a song called [name] by [artists] is [track].
bool isSameSong(Track track, String name, Iterable<String> artists) {
  final title = plainTitle(track.name);
  final by = plainTitle(track.artistName);
  return title.isNotEmpty &&
      title == plainTitle(name) &&
      artists
          .map(plainTitle)
          .any((artist) => artist.isNotEmpty && by.contains(artist));
}

/// A song a service offers for one looked for.
typedef SongOffer = ({
  String id,
  String name,
  Iterable<String> artists,
  int seconds,
});

final _signs = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The one of [offers] that is [track]. Of several with its title, the
/// recording as long as it comes first, and one with another addition to the
/// title and another length, as of a concert, is not it.
String? closestSong(Track track, Iterable<SongOffer> offers) {
  String whole(String name) => name.toLowerCase().replaceAll(_signs, '');
  final title = whole(track.name);
  String? best;
  var least = 1 << 30;
  for (final offer in offers) {
    if (!isSameSong(track, offer.name, offer.artists)) continue;
    final apart = track.duration > 0 && offer.seconds > 0
        ? (track.duration - offer.seconds).abs()
        : 0;
    final other = whole(offer.name) != title;
    if (other && apart > 10) continue;
    final cost = (apart > 3 ? apart * 2 : 0) + (other ? 1 : 0);
    if (cost < least) (best, least) = (offer.id, cost);
  }
  return best;
}

/// A date as a service writes it, or null.
DateTime? serviceDate(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;
