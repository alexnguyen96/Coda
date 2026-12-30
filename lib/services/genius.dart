import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/constants/app_info.dart';
import 'package:mornye/utils/artist_utils.dart';
import 'package:mornye/utils/song_titles.dart';
import 'package:mornye/utils/ttl_cache.dart';

/// What somebody wrote about a few words of a song.
@immutable
class MeaningNote {
  const MeaningNote({
    required this.words,
    required this.text,
    this.votes = 0,
    this.page,
  });

  /// The words of the song, over one or several lines.
  final String words;
  final String text;
  final int votes;
  final Uri? page;
}

/// What a song and its lines are about.
class SongMeaning {
  SongMeaning({this.about = '', this.notes = const [], this.page});

  final String about;
  final List<MeaningNote> notes;
  final Uri? page;

  bool get isEmpty => about.isEmpty && notes.isEmpty;

  late final _words = [for (final note in notes) _joined(note.words)];
  final _byLine = <String, MeaningNote?>{};

  /// A shorter line says too little to belong to a note.
  static const _least = 8;

  /// The note on a [line] of the lyrics, the one people like most.
  MeaningNote? noteFor(String line) => _byLine.putIfAbsent(line, () {
    final wanted = _joined(line);
    if (wanted.length < _least) return null;
    MeaningNote? best;
    for (final (index, words) in _words.indexed) {
      final fits =
          words.contains(wanted) ||
          words.length >= _least && wanted.contains(words);
      if (fits && (best == null || notes[index].votes > best.votes)) {
        best = notes[index];
      }
    }
    return best;
  });

  static String _joined(String text) => nameWords(text).replaceAll(' ', '');
}

enum GeniusFailure { key, network }

class GeniusException implements Exception {
  const GeniusException(this.failure);

  final GeniusFailure failure;

  @override
  String toString() => 'GeniusException(${failure.name})';
}

/// Reads song meanings from Genius with the listener's own free key.
class Genius {
  Genius({http.Client? client}) : _client = client ?? http.Client();

  static final instance = Genius();

  /// Where the key is made.
  static final keyPage = Uri.https('genius.com', '/api-clients');

  /// The results of a browser search for a song.
  static Uri searchPage(String title, String artist) => Uri.https(
    'genius.com',
    '/search',
    {'q': '${plainSongTitle(title)} $artist'.trim()},
  );

  static const _pageSize = 50;
  static const _pages = 2;

  final http.Client _client;
  final _known = TtlCache<SongMeaning>(
    const Duration(hours: 6),
    maxEntries: 40,
  );

  /// What Genius says of a song, empty when it does not know it. Throws a
  /// [GeniusException].
  Future<SongMeaning> find({
    required String title,
    required String artist,
    required String key,
  }) async {
    final name = '$title\n$artist';
    final known = _known.get(name);
    if (known != null) return known;
    final song = await _search(title, artist, key);
    final meaning = song == null
        ? SongMeaning()
        : await _read(song.id, song.page, key);
    _known.set(name, meaning);
    return meaning;
  }

  Future<({int id, Uri? page})?> _search(
    String title,
    String artist,
    String key,
  ) async {
    final artists = splitArtistNames(artist);
    final plain = plainSongTitle(title);
    if (plain.isEmpty || artists.isEmpty) return null;
    final answer = await _get('/search', {'q': '$plain ${artists.first}'}, key);
    final wanted = nameWords(plain);
    final by = [
      for (final artist in artists)
        if (nameWords(artist) case final words when words.isNotEmpty) words,
    ];
    ({int id, Uri? page})? close;
    for (final hit in _maps(answer['hits'])) {
      final song = hit['result'];
      if (song is! Map<String, Object?>) continue;
      final id = song['id'];
      final singers = ' ${nameWords('${song['artist_names'] ?? ''}')} ';
      if (id is! int || !by.any((name) => singers.contains(' $name '))) {
        continue;
      }
      final found = nameWords(plainSongTitle('${song['title'] ?? ''}'));
      final result = (id: id, page: _address(song['url']));
      if (found == wanted) return result;
      // A radio edit or a live version tells the same story.
      if (found.isNotEmpty &&
          ('$found '.startsWith('$wanted ') ||
              '$wanted '.startsWith('$found '))) {
        close ??= result;
      }
    }
    return close;
  }

  Future<SongMeaning> _read(int id, Uri? page, String key) async {
    final (song, notes) =
        await (
          _get('/songs/$id', const {'text_format': 'plain'}, key),
          _notes(id, key),
        ).wait.onError<ParallelWaitError<Object?, Object?>>(
          (error, _) => throw const GeniusException(GeniusFailure.network),
        );
    final about = switch (song['song']) {
      {'description': {'plain': final String text}} => _said(text),
      _ => '',
    };
    return SongMeaning(about: about, notes: notes, page: page);
  }

  Future<List<MeaningNote>> _notes(int id, String key) async {
    final notes = <MeaningNote>[];
    for (var page = 1; page <= _pages; page++) {
      final answer = await _get('/referents', {
        'song_id': '$id',
        'text_format': 'plain',
        'per_page': '$_pageSize',
        'page': '$page',
      }, key);
      final referents = _maps(answer['referents']).toList();
      for (final referent in referents) {
        final words = '${referent['fragment'] ?? ''}'.trim();
        if (words.isEmpty) continue;
        MeaningNote? best;
        for (final annotation in _maps(referent['annotations'])) {
          final text = switch (annotation['body']) {
            {'plain': final String text} => _said(text),
            _ => '',
          };
          final votes = switch (annotation['votes_total']) {
            final int votes => votes,
            _ => 0,
          };
          // People voted a wrong one down.
          if (text.isEmpty || votes < 0) continue;
          if (best == null || votes > best.votes) {
            best = MeaningNote(
              words: words,
              text: text,
              votes: votes,
              page: _address(annotation['url']),
            );
          }
        }
        if (best != null) notes.add(best);
      }
      if (referents.length < _pageSize) break;
    }
    return notes;
  }

  Future<Map<String, Object?>> _get(
    String path,
    Map<String, String> query,
    String key,
  ) async {
    final http.Response response;
    try {
      response = await _client
          .get(
            Uri.https('api.genius.com', path, query),
            headers: {
              'Authorization': 'Bearer $key',
              'User-Agent': '${AppInfo.appName}/${AppInfo.version}',
            },
          )
          .timeout(const Duration(seconds: 15));
    } on Exception {
      throw const GeniusException(GeniusFailure.network);
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const GeniusException(GeniusFailure.key);
    }
    if (response.statusCode == 404) return const {};
    try {
      if (response.statusCode == 200) {
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        if (body case {'response': final Map<String, Object?> answer}) {
          return answer;
        }
      }
    } on FormatException {
      // Told below.
    }
    throw const GeniusException(GeniusFailure.network);
  }

  static Iterable<Map<String, Object?>> _maps(Object? rows) =>
      rows is List ? rows.whereType<Map<String, Object?>>() : const [];

  /// Genius writes a lone question mark where nobody has said anything.
  static String _said(String text) => text.trim() == '?' ? '' : text.trim();

  static Uri? _address(Object? url) {
    final address = url is String ? Uri.tryParse(url) : null;
    return address != null &&
            address.isScheme('https') &&
            (address.host == 'genius.com' ||
                address.host.endsWith('.genius.com'))
        ? address
        : null;
  }
}
