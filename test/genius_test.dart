import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/genius.dart';

http.Response _json(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

Map<String, Object?> _hit(int id, String title, String artists) => {
  'type': 'song',
  'result': {
    'id': id,
    'title': title,
    'artist_names': artists,
    'url': 'https://genius.com/song-$id',
  },
};

Map<String, Object?> _note(
  String words,
  List<(String, int)> notes, {
  String url = 'https://genius.com/1',
}) => {
  'fragment': words,
  'annotations': [
    for (final (text, votes) in notes)
      {
        'body': {'plain': text},
        'votes_total': votes,
        'url': url,
      },
  ],
};

void main() {
  late List<http.Request> asked;
  setUp(() => asked = []);

  Genius genius(Object? Function(Uri url) answer) => Genius(
    client: MockClient((request) async {
      asked.add(request);
      final value = answer(request.url);
      return value is http.Response ? value : _json({'response': value});
    }),
  );

  Future<SongMeaning> find(Genius genius) => genius.find(
    title: 'Glass Harbor (feat. Guest)',
    artist: 'Nova Lane, Guest',
    key: 'example-key',
  );

  test('finds the song of the artist and reads its notes', () async {
    final from = genius(
      (url) => switch (url.path) {
        '/search' => {
          'hits': [
            _hit(1, 'Glass Harbor', 'Someone Else'),
            _hit(2, 'Glass Harbor (Live)', 'Nova Lane'),
            _hit(3, 'Glass Harbor (Ft. Guest)', 'Nova Lane'),
          ],
        },
        '/songs/3' => {
          'song': {
            'description': {'plain': 'A song about a harbor.\n'},
          },
        },
        '/referents' => {
          'referents': [
            _note('Boats of glass\nin the bay', [
              ('Wrong', -3),
              ('Good', 4),
              ('Better', 9),
            ]),
            _note('Boats of glass', [
              ('Only the boats', 2),
            ], url: 'https://elsewhere.invalid/1'),
            _note('[Chorus]', [('?', 5)]),
            _note('', [('Of nothing', 5)]),
          ],
        },
        _ => _json(null, 404),
      },
    );
    final meaning = await find(from);
    expect(asked.first.url.host, 'api.genius.com');
    expect(asked.first.url.queryParameters['q'], 'Glass Harbor Nova Lane');
    expect(
      asked.every(
        (request) => request.headers['Authorization'] == 'Bearer example-key',
      ),
      isTrue,
    );
    expect(meaning.about, 'A song about a harbor.');
    expect('${meaning.page}', 'https://genius.com/song-3');
    expect(
      [for (final note in meaning.notes) (note.words, note.text)],
      [
        ('Boats of glass\nin the bay', 'Better'),
        ('Boats of glass', 'Only the boats'),
      ],
    );
    expect(meaning.notes.last.page, isNull);

    // A line of the lyrics finds the best liked note, however it is written.
    expect(meaning.noteFor('Boats of glass,')?.text, 'Better');
    // Too little to tell whose words they are.
    expect(meaning.noteFor('The bay'), isNull);
    expect(meaning.noteFor('Oh, boats of glass in the bay!')?.text, 'Better');
    expect(meaning.noteFor('Something else'), isNull);

    // It is known now.
    final asks = asked.length;
    await find(from);
    expect(asked, hasLength(asks));
  });

  test('a live version will do, another artist will not', () async {
    Genius with_(List<Object?> hits) => genius(
      (url) => switch (url.path) {
        '/search' => {'hits': hits},
        _ => const <String, Object?>{},
      },
    );
    await find(with_([_hit(2, 'Glass Harbor (Live)', 'Nova Lane')]));
    expect(asked.map((request) => request.url.path), contains('/songs/2'));
    asked.clear();
    final none = await find(
      with_([
        _hit(1, 'Glass Harbor', 'Novalane'),
        _hit(2, 'Glasses', 'Nova Lane'),
      ]),
    );
    expect(none.isEmpty, isTrue);
    expect(asked, hasLength(1));
  });

  test('a second page is read when the first is full', () async {
    final meaning = await find(
      genius(
        (url) => switch (url.path) {
          '/search' => {
            'hits': [_hit(3, 'Glass Harbor', 'Nova Lane')],
          },
          '/referents' => {
            'referents': List.filled(
              url.queryParameters['page'] == '1' ? 50 : 3,
              _note('Boats of glass', [('Boats', 1)]),
            ),
          },
          _ => const <String, Object?>{},
        },
      ),
    );
    expect(meaning.notes, hasLength(53));
  });

  test('says whether the key or the way there is at fault', () async {
    Matcher fails(GeniusFailure failure) => throwsA(
      isA<GeniusException>().having((e) => e.failure, 'failure', failure),
    );
    await expectLater(
      find(genius((_) => _json({'meta': <String, Object?>{}}, 401))),
      fails(GeniusFailure.key),
    );
    await expectLater(
      find(genius((_) => _json('busy', 503))),
      fails(GeniusFailure.network),
    );
    await expectLater(
      find(genius((_) => http.Response('<html>', 200))),
      fails(GeniusFailure.network),
    );
    await expectLater(
      find(genius((_) => throw http.ClientException('gone'))),
      fails(GeniusFailure.network),
    );
  });
}
