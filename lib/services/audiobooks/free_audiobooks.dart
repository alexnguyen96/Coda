import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/services/podcasts/podcast_directory.dart';
import 'package:mornye/utils/ttl_cache.dart';

/// A recording of a book in the public domain, read by volunteers.
@immutable
class FreeAudiobook {
  const FreeAudiobook({
    required this.id,
    required this.title,
    this.author = '',
    this.length = '',
  });

  /// The name of its item in the archive that holds the files.
  final String id;
  final String title;
  final String author;

  /// As the archive writes it: `11:14:43`.
  final String length;

  String get imageUrl => 'https://$_archive/services/img/$id';
}

const _archive = 'archive.org';
const _catalogue = 'librivox.org';

/// Whether [feedUrl] is the feed of a free audiobook.
bool isFreeAudiobookFeed(String feedUrl) =>
    Uri.tryParse(feedUrl)?.host == _catalogue;

/// The languages with more than a few books, with the names the archive
/// files them under.
const freeAudiobookLanguages = <String, List<String>>{
  'en': ['eng', 'English'],
  'de': ['ger', 'deu', 'German'],
  'es': ['spa', 'Spanish'],
  'fr': ['fre', 'fra', 'French'],
  'nl': ['dut', 'nld', 'Dutch'],
  'pt': ['por', 'Portuguese'],
  'it': ['ita', 'Italian'],
  'el': ['gre', 'ell', 'grc', 'Greek'],
  'ru': ['rus', 'Russian'],
  'ja': ['jpn', 'Japanese'],
  'pl': ['pol', 'Polish'],
  'zh': ['chi', 'zho', 'Chinese'],
  'he': ['heb', 'Hebrew'],
  'fi': ['fin', 'Finnish'],
  'sv': ['swe', 'Swedish'],
  'ca': ['cat', 'Catalan'],
  'da': ['dan', 'Danish'],
};

/// The free audiobooks of LibriVox: the archive that keeps their files finds
/// them by popularity, and the catalogue names the feed with the chapters.
class FreeAudiobooks {
  FreeAudiobooks({http.Client? client}) : _client = client ?? http.Client();

  static final instance = FreeAudiobooks();

  final http.Client _client;
  final _found = TtlCache<List<FreeAudiobook>>(
    const Duration(minutes: 30),
    maxEntries: 50,
  );
  final _feeds = TtlCache<String>(const Duration(hours: 6), maxEntries: 200);

  static const _count = 60;

  /// The books played the most, or those whose title or author holds each
  /// word of [term]. [language] is a key of [freeAudiobookLanguages].
  Future<List<FreeAudiobook>> find({String term = '', String? language}) async {
    // What is left has no meaning of its own in the archive's queries.
    final words = term
        .toLowerCase()
        .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
        .where((word) => word.isNotEmpty && !_operators.contains(word))
        .toList();
    if (words.isEmpty && term.trim().isNotEmpty) return const [];
    final key = '$language|${words.join(' ')}';
    final kept = _found.get(key);
    if (kept != null) return kept;
    final names = freeAudiobookLanguages[language];
    final data = await readDirectoryJson(
      _client,
      Uri.https(_archive, '/advancedsearch.php', {
        'q': [
          'collection:librivoxaudio',
          'mediatype:audio',
          for (final word in words) '(title:($word*) OR creator:($word*))',
          if (names != null) 'language:(${names.join(' OR ')})',
        ].join(' AND '),
        'fl[]': ['identifier', 'title', 'creator', 'runtime'],
        'sort[]': 'downloads desc',
        'rows': '$_count',
        'output': 'json',
      }),
    );
    final books = _books(data);
    _found.set(key, books);
    return books;
  }

  static const _operators = {'and', 'or', 'not', 'to'};

  static List<FreeAudiobook> _books(Object? data) {
    if (data case {'response': {'docs': final List<Object?> rows}}) {
      return List.unmodifiable([
        for (final row in rows)
          if (row case {
            'identifier': final String id,
            'title': final Object title,
          } when _identifier.hasMatch(id))
            FreeAudiobook(
              id: id,
              title: _text(title),
              author: _text(row['creator']),
              length: _text(row['runtime']),
            ),
      ]);
    }
    throw const PodcastDirectoryException(PodcastDirectoryError.badAnswer);
  }

  static final _identifier = RegExp(r'^[\w.-]+$');

  static String _text(Object? value) => switch (value) {
    final List<Object?> list => list.map(_text).join(', '),
    null => '',
    _ => '$value'.trim(),
  };

  /// The feed with the chapters of [book], or null when the catalogue does
  /// not list it.
  Future<String?> feedOf(FreeAudiobook book) async {
    final kept = _feeds.get(book.id);
    if (kept != null) return kept;
    for (final title in _catalogueTitles(book.title)) {
      final Object? data;
      try {
        data = await readDirectoryJson(
          _client,
          Uri.https(_catalogue, '/api/feed/audiobooks/', {
            // The start of a title; the catalogue finds nothing else.
            'title': '^$title',
            'fields': '{id,url_zip_file}',
            'limit': '100',
            'format': 'json',
          }),
        );
      } on PodcastDirectoryException catch (error) {
        // Its way of saying that nothing matched.
        if (error.status == 404) continue;
        rethrow;
      }
      if (data case {'books': final List<Object?> books}) {
        for (final entry in books) {
          if (entry case {
            'id': final Object id,
            'url_zip_file': final String files,
          } when files.contains('/${book.id}/')) {
            final feed = 'https://$_catalogue/rss/$id';
            _feeds.set(book.id, feed);
            return feed;
          }
        }
      }
    }
    return null;
  }

  static final _article = RegExp(
    r"^(the|an?|le|la|les|der|die|das|el|los|las|il|lo|gli|i)\s+",
    caseSensitive: false,
  );
  static final _version = RegExp(r'\s*[(\[][^()\[\]]*[)\]]\s*$');

  /// The ways the catalogue may have [title]: it drops the article in front
  /// and writes the version after it in its own words.
  static Set<String> _catalogueTitles(String title) {
    final plain = title.replaceFirst(_version, '').trim();
    return {plain.replaceFirst(_article, ''), plain, title.trim()}..remove('');
  }
}
