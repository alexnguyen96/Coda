import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/audiobooks/free_audiobooks.dart';
import 'package:mornye/services/podcasts/podcast_directory.dart';
import 'package:mornye/services/podcasts/podcast_feed_parser.dart';

http.Response _json(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

http.Response _found(List<Map<String, Object?>> rows) => _json({
  'response': {'numFound': rows.length, 'docs': rows},
});

const _book = FreeAudiobook(
  id: 'glassharbor_v2_librivox',
  title: 'The Glass Harbor (Version 2)',
);

void main() {
  test('finds books by popularity, each word in the title or author', () async {
    final asked = <Uri>[];
    final books = FreeAudiobooks(
      client: MockClient((request) async {
        asked.add(request.url);
        return _found([
          {
            'identifier': 'glassharbor_librivox',
            'title': 'The Glass Harbor',
            'creator': ['Nova Lane', 'Example Author'],
            'runtime': '11:14:43',
          },
          {'identifier': '../escape', 'title': 'Not an item'},
          {'identifier': 'no_title'},
        ]);
      }),
    );
    final found = await books.find(term: 'glass AND (harbor)', language: 'de');
    expect(found, hasLength(1));
    expect(found.single.author, 'Nova Lane, Example Author');
    expect(found.single.length, '11:14:43');
    expect(found.single.imageUrl, contains('/glassharbor_librivox'));

    final query = asked.single.queryParametersAll;
    expect(query['sort[]'], ['downloads desc']);
    expect(query['fl[]'], containsAll(['identifier', 'title']));
    expect(
      query['q']!.single,
      'collection:librivoxaudio AND mediatype:audio'
      ' AND (title:(glass*) OR creator:(glass*))'
      ' AND (title:(harbor*) OR creator:(harbor*))'
      ' AND language:(ger OR deu OR German)',
    );

    // The same question is answered from memory, a blank one is the chart.
    await books.find(term: ' Glass  harbor', language: 'de');
    expect(asked, hasLength(1));
    await books.find();
    expect(
      asked.last.queryParameters['q'],
      'collection:librivoxaudio AND mediatype:audio',
    );
    // Nothing but signs matches nothing, and is not the chart either.
    expect(await books.find(term: '***'), isEmpty);
    expect(asked, hasLength(2));
  });

  test('opens the feed of this recording, not of another version', () async {
    final titles = <String>[];
    final books = FreeAudiobooks(
      client: MockClient((request) async {
        titles.add(request.url.queryParameters['title']!);
        return _json({
          'books': [
            for (final (id, item) in [
              (7, 'glassharbor_librivox'),
              (9, 'glassharbor_v2_librivox'),
            ])
              {
                'id': '$id',
                'url_zip_file':
                    'https://archive.org/compress/$item/formats=MP3&file=/x.zip',
              },
          ],
        });
      }),
    );
    final feed = await books.feedOf(_book);
    expect(feed, 'https://librivox.org/rss/9');
    expect(isFreeAudiobookFeed(feed!), isTrue);
    expect(isFreeAudiobookFeed('https://example.invalid/rss/9'), isFalse);
    // The catalogue files titles without their article.
    expect(titles, ['^Glass Harbor']);
    await books.feedOf(_book);
    expect(titles, hasLength(1));
  });

  test('asks for the whole title before it gives up', () async {
    final titles = <String>[];
    final books = FreeAudiobooks(
      client: MockClient((request) async {
        titles.add(request.url.queryParameters['title']!);
        return _json({'error': 'Audiobooks could not be found'}, 404);
      }),
    );
    expect(await books.feedOf(_book), isNull);
    expect(titles, [
      '^Glass Harbor',
      '^The Glass Harbor',
      '^The Glass Harbor (Version 2)',
    ]);
  });

  test('a catalogue that is down says so', () {
    final books = FreeAudiobooks(
      client: MockClient((_) async => http.Response('', 503)),
    );
    for (final ask in [books.feedOf(_book), books.find()]) {
      expect(
        ask,
        throwsA(
          isA<PodcastDirectoryException>().having(
            (error) => error.status,
            'status',
            503,
          ),
        ),
      );
    }
  });

  test('chapters without a date follow their numbers', () {
    String item(int number, {String date = ''}) =>
        '<item><title>Chapter $number</title>'
        '<itunes:episode>$number</itunes:episode>$date'
        '<enclosure url="https://example.invalid/$number.mp3" '
        'type="audio/mpeg" length="0"/></item>';
    List<String> titles(String items) => [
      for (final episode in parsePodcastFeed(
        Uint8List.fromList(
          utf8.encode(
            '<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" '
            'version="2.0"><channel><title>Glass Harbor</title>'
            '<itunes:type>serial</itunes:type>$items</channel></rss>',
          ),
        ),
        Uri.parse('https://example.invalid/rss/9'),
      ).episodes)
        episode.title,
    ];
    // Newest first, as every feed; a serial show turns the list around.
    expect(titles(item(1) + item(2) + item(3)), [
      'Chapter 3',
      'Chapter 2',
      'Chapter 1',
    ]);
    expect(
      titles(
        item(1) +
            item(2, date: '<pubDate>Tue, 02 Jan 2024 10:00:00 GMT</pubDate>') +
            item(3),
      ),
      ['Chapter 2', 'Chapter 3', 'Chapter 1'],
    );
    // One without a number leaves the order of the feed.
    expect(
      titles(
        '${item(1)}<item><title>Extra</title><enclosure '
        'url="https://example.invalid/x.mp3" type="audio/mpeg"/></item>'
        '${item(3)}',
      ),
      ['Chapter 1', 'Extra', 'Chapter 3'],
    );
  });
}
