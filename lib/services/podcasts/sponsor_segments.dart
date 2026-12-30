import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/models/episode_part.dart';
import 'package:mornye/services/media_skips.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/podcasts/podcast_models.dart';

/// Finds the Spotify id of the episode called [title] of [show] that plays
/// for [length]; null when there is none.
typedef EpisodeIdFinder =
    Future<String?> Function({
      required String title,
      required String show,
      required Duration length,
    });

/// A part someone marked in the episode as they had it, which played for
/// [of]; null when that is not known.
typedef SponsorSegment = ({
  String id,
  String category,
  Duration start,
  Duration end,
  Duration? of,
});

/// The parts of podcast episodes the SponsorBlock community marked
/// (https://sponsor.ajay.app, data under CC BY-NC-SA 4.0). It knows episodes
/// by their Spotify id, and is only told the first four characters of the
/// id's hash, which thousands share.
class SponsorSegments {
  SponsorSegments({http.Client? client}) : _client = client ?? http.Client();

  /// How the community calls the parts.
  static const categories = {
    'sponsor': EpisodePart.sponsor,
    'selfpromo': EpisodePart.selfPromotion,
    'intro': EpisodePart.introOutro,
    'outro': EpisodePart.introOutro,
    'interaction': EpisodePart.reminder,
  };

  /// How much longer or shorter a copy may be for its parts to be at the
  /// same place; an ad put in for one listener moves all that follows.
  static const tolerance = Duration(seconds: 3);

  static const _shortest = Duration(seconds: 1);
  static const _timeout = Duration(seconds: 15);
  static const _kept = 48;

  final http.Client _client;
  final _ids = <String, String?>{};
  final _segments = <String, List<SponsorSegment>>{};

  void close() => _client.close();

  /// The [parts] of [media], which plays for [length], to jump over; null
  /// when they cannot be looked up now.
  Future<List<MediaSkip>?> find(
    PlayableMedia media, {
    required Duration length,
    required Set<EpisodePart> parts,
    required EpisodeIdFinder episodeId,
  }) async {
    final key = '${media.id} ${length.inSeconds}';
    try {
      if (!_ids.containsKey(key)) {
        final id = await episodeId(
          title: media.title,
          show: media.artist,
          length: length,
        );
        _keep(_ids, key, id);
      }
      final id = _ids[key];
      if (id == null) return const [];
      final segments = _segments[id] ?? await _ask(id);
      if (segments == null) return null;
      _keep(_segments, id, segments);
      return usable(segments, length: length, parts: parts);
    } on TimeoutException {
      return null;
    } on http.ClientException {
      return null;
    } on IOException {
      return null;
    }
  }

  static void _keep<T>(Map<String, T> kept, String key, T value) {
    kept
      ..remove(key)
      ..[key] = value;
    if (kept.length > _kept) kept.remove(kept.keys.first);
  }

  Future<List<SponsorSegment>?> _ask(String id) async {
    final hash = sha256.convert(utf8.encode(id)).toString();
    final response = await _client
        .get(
          Uri.https(
            'sponsor.ajay.app',
            '/api/skipSegments/${hash.substring(0, 4)}',
            {
              'service': 'Spotify',
              'categories': jsonEncode([...categories.keys]),
              'actionTypes': '["skip"]',
            },
          ),
          headers: const {
            'User-Agent': podcastUserAgent,
            'X-CLIENT-NAME': podcastUserAgent,
          },
        )
        .timeout(_timeout);
    return switch (response.statusCode) {
      200 => read(utf8.decode(response.bodyBytes, allowMalformed: true), id),
      404 => const [],
      _ => null,
    };
  }

  /// What an answer tells of the episode [id]; it lists others whose hash
  /// begins the same. Null when it cannot be read.
  static List<SponsorSegment>? read(String body, String id) {
    final Object? episodes;
    try {
      episodes = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (episodes is! List) return null;
    return [
      for (final episode in episodes)
        if (episode case {
          'videoID': final String of,
          'segments': final List<dynamic> segments,
        } when of == id)
          for (final segment in segments) ?_segment(segment),
    ];
  }

  static SponsorSegment? _segment(Object? value) {
    if (value case {
      'segment': [final num start, final num end],
      'category': final String category,
    } when value['actionType'] == null || value['actionType'] == 'skip') {
      final of = value['videoDuration'];
      return (
        id: '${value['UUID'] ?? '$start-$end'}',
        category: category,
        start: _seconds(start),
        end: _seconds(end),
        of: of is num && of > 0 ? _seconds(of) : null,
      );
    }
    return null;
  }

  static Duration _seconds(num value) =>
      Duration(milliseconds: (value * 1000).round());

  /// The [parts] among [segments] that lie where they do in a copy of
  /// [length], in order. Those that touch are one.
  static List<MediaSkip> usable(
    List<SponsorSegment> segments, {
    required Duration length,
    required Set<EpisodePart> parts,
  }) {
    final skips = <MediaSkip>[];
    final ordered = [...segments]..sort((a, b) => a.start.compareTo(b.start));
    for (final segment in ordered) {
      final part = categories[segment.category];
      final of = segment.of;
      if (part == null ||
          !parts.contains(part) ||
          of != null && (of - length).abs() > tolerance) {
        continue;
      }
      final end = segment.end > length ? length : segment.end;
      if (end - segment.start < _shortest) continue;
      final last = skips.lastOrNull;
      if (last == null || segment.start > last.end + _shortest) {
        skips.add(
          MediaSkip(id: segment.id, start: segment.start, end: end, part: part),
        );
        continue;
      }
      skips.last = MediaSkip(
        id: '${last.id}+${segment.id}',
        start: last.start,
        end: end > last.end ? end : last.end,
        part: last.part,
      );
    }
    return skips;
  }
}
