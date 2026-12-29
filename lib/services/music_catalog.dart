import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/utils/request_pace.dart';
import 'package:mornye/utils/ttl_cache.dart';

typedef CatalogArtist = ({String id, String name, String? picture});

typedef CatalogRelease = ({
  String id,
  String title,
  String? cover,
  DateTime date,

  /// album, single or ep.
  String kind,

  /// How many people there keep it.
  int fans,
  bool explicit,
});

typedef CatalogSong = ({
  String id,
  String title,
  String artist,
  String album,
  String? cover,
  String? isrc,
  String? preview,
  int seconds,
  bool explicit,
});

/// Looks up pictures, release dates and song codes by name in the open
/// catalog Mornye already asks for a song's details. Requests carry the name
/// that is looked up and nothing about who asks.
class MusicCatalog {
  MusicCatalog({http.Client? client, RequestPace? pace})
    : _client = client ?? http.Client(),
      _pace = pace ?? RequestPace(const Duration(milliseconds: 120));

  static const _host = 'api.deezer.com';

  final http.Client _client;

  /// The catalog takes fifty requests every five seconds.
  final RequestPace _pace;
  final _artists = TtlCache<CatalogArtist?>(
    const Duration(hours: 12),
    maxEntries: 400,
  );
  final _asking = <String, Future<CatalogArtist?>>{};

  Future<List<Map<String, dynamic>>> _list(
    String path,
    Map<String, String> query,
  ) => _pace.run(() async {
    final response = await _client
        .get(Uri.https(_host, path, query))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw http.ClientException('Catalog answered ${response.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    // An error, such as too many requests, comes with status 200 too.
    if (decoded is! Map || decoded['data'] is! List) {
      throw const FormatException('Invalid catalog response');
    }
    return (decoded['data'] as List).whereType<Map<String, dynamic>>().toList();
  });

  /// The artist called [name], or null for a name nobody there has.
  Future<CatalogArtist?> artist(String name) async {
    final key = catalogName(name);
    if (key.isEmpty) return null;
    if (_artists.get(key) case final known?) return known;
    return _asking[key] ??= _askArtist(name, key).whenComplete(() {
      // Not returned: it would wait for itself.
      _asking.remove(key);
    });
  }

  Future<CatalogArtist?> _askArtist(String name, String key) async {
    final found = await _list('/search/artist', {'q': name, 'limit': '6'});
    for (final entry in found) {
      if (catalogName('${entry['name']}') != key) continue;
      final artist = (
        id: '${entry['id']}',
        name: '${entry['name']}',
        picture: _picture(entry['picture_big']),
      );
      _artists.set(key, artist);
      return artist;
    }
    return null;
  }

  Future<List<CatalogRelease>> releases(String artistId) async {
    final found = await _list('/artist/$artistId/albums', {'limit': '100'});
    return [
      for (final entry in found)
        if (DateTime.tryParse('${entry['release_date']}') case final date?)
          (
            id: '${entry['id']}',
            title: '${entry['title']}',
            cover: _picture(entry['cover_big']),
            date: date,
            kind: '${entry['record_type']}',
            fans: entry['fans'] is int ? entry['fans'] as int : 0,
            explicit: entry['explicit_lyrics'] == true,
          ),
    ];
  }

  /// The cover of [album], or null when the catalog has none by that artist.
  Future<String?> cover(String album, String artist) async {
    final found = await _list('/search/album', {
      'q': 'artist:"${_quoted(artist)}" album:"${_quoted(album)}"',
      'limit': '6',
    });
    for (final entry in found) {
      if (!_same('${entry['title']}', album)) continue;
      if (_picture(entry['cover_big']) case final cover?) return cover;
    }
    return null;
  }

  Future<CatalogSong?> song(String title, String artist) async {
    final found = await _list('/search/track', {
      'q': 'artist:"${_quoted(artist)}" track:"${_quoted(title)}"',
      'limit': '6',
    });
    for (final entry in found) {
      final by = entry['artist'];
      final on = entry['album'];
      if (by is! Map || !_same('${by['name']}', artist)) continue;
      if (!_same('${entry['title']}', title)) continue;
      return (
        id: '${entry['id']}',
        title: '${entry['title']}',
        artist: '${by['name']}',
        album: on is Map ? '${on['title']}' : '',
        cover: on is Map ? _picture(on['cover_big']) : null,
        isrc: _filled(entry['isrc']),
        preview: _filled(entry['preview']),
        seconds: entry['duration'] is int ? entry['duration'] as int : 0,
        explicit: entry['explicit_lyrics'] == true,
      );
    }
    return null;
  }

  /// A fresh link to the preview of the song numbered [id]: they expire
  /// within the hour.
  Future<String?> preview(String id) => _pace.run(() async {
    final response = await _client
        .get(Uri.https(_host, '/track/$id'))
        .timeout(const Duration(seconds: 20));
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    return decoded is Map ? _filled(decoded['preview']) : null;
  });

  void close() => _client.close();
}

String? _filled(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

/// An address with no picture code in it is the catalog's empty picture.
String? _picture(Object? value) {
  final url = _filled(value);
  return url == null || url.contains('//500x500') ? null : url;
}

String _quoted(String value) => value.replaceAll('"', ' ');

final _aside = RegExp(r'\s*[\(\[][^\)\]]*[\)\]]');
final _marks = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// A name as it is compared: without case, punctuation or a leading article.
String catalogName(String name) {
  final plain = name.toLowerCase().replaceAll('&', 'and');
  final words = plain.replaceAll(_marks, ' ').trim();
  final kept = words.startsWith('the ') ? words.substring(4) : words;
  return kept.isEmpty ? plain.trim() : kept;
}

/// Whether two titles name the same thing, with or without what stands in
/// brackets after them.
bool _same(String one, String other) {
  if (catalogName(one) == catalogName(other)) return true;
  final plain = catalogName(one.replaceAll(_aside, ''));
  return plain.isNotEmpty && plain == catalogName(other.replaceAll(_aside, ''));
}
