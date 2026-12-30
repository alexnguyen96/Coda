import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/providers/song_credits_provider.dart';
import 'package:mornye/services/podcasts/podcast_directory.dart';
import 'package:mornye/services/song_credits.dart';

const _song = (
  title: 'Glass Harbor (feat. Guest) - Remastered 2011',
  artist: 'Nova Lane & Guest',
  isrc: 'AA-9BQ-22-00061',
  seconds: 200,
  composer: '',
);

String _id(int n) => '00000000-0000-0000-0000-${'$n'.padLeft(12, '0')}';

http.Response _json(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

Map<String, Object?> _recording(
  int n, {
  String title = 'Glass Harbor',
  int? length = 200000,
  String note = '',
  bool video = false,
  int releases = 1,
}) => {
  'id': _id(n),
  'title': title,
  'length': length,
  'disambiguation': note,
  'video': video,
  'releases': List.filled(releases, <String, Object?>{}),
};

Map<String, Object?> _by(
  String type,
  String name, {
  List<String> how = const [],
  String credited = '',
}) => {
  'type': type,
  'attributes': how,
  'target-credit': credited,
  'artist': {'id': 'id-$name', 'name': name},
};

/// Each group with its people, as `name: role, role`.
Map<String, List<String>> _told(SongCredits credits) => {
  for (final MapEntry(:key, :value) in credits.groups.entries)
    key.name: [
      for (final person in value) '${person.name}: ${person.roles.join(', ')}',
    ],
};

void main() {
  late List<Uri> asked;
  setUp(() => asked = []);

  /// Answers each path with what [answers] has for it, 404 without one.
  SongCreditsFinder finder(Map<String, Object?> answers) => SongCreditsFinder(
    pause: Duration.zero,
    client: MockClient((request) async {
      asked.add(request.url);
      final answer = answers[request.url.path.replaceFirst('/ws/2/', '')];
      if (answer is List<http.Response>) return answer.removeAt(0);
      return answer == null ? _json({'error': 'none'}, 404) : _json(answer);
    }),
  );

  test('names everyone once, with all they did', () async {
    final credits = await finder({
      'isrc/AA9BQ2200061': {
        'recordings': [_recording(1)],
      },
      'recording/${_id(1)}': {
        'relations': [
          _by('instrument', 'Kim Vale', how: ['drums (drum set)', 'guest']),
          _by('instrument', 'Kim Vale', how: ['bass guitar']),
          _by('producer', 'Sam Ode'),
          _by('producer', 'Mo Reed', how: ['executive']),
          _by('producer', 'Li Fern', how: ['co']),
          _by('mix', 'Sam Ode'),
          _by('engineer', 'Jo Birch', how: ['assistant']),
          _by('vocal', 'Nova Lane', how: ['lead vocals']),
          _by('vocal', 'Kim Vale', credited: 'K. Vale'),
          _by('phonographic copyright', 'A Label'),
          {
            'type': 'performance',
            'work': {
              'relations': [
                _by('composer', 'Nova Lane'),
                _by('lyricist', 'Nova Lane'),
                _by('writer', 'Sam Ode'),
                _by('publishing', 'A Publisher'),
                {'type': 'based on', 'work': <String, Object?>{}},
              ],
            },
          },
          {'type': 'url', 'url': <String, Object?>{}},
        ],
      },
    }).find(_song);
    expect(_told(credits), {
      'performed': [
        'Nova Lane: lead vocals',
        'K. Vale: vocals, drums, bass guitar',
      ],
      'written': ['Nova Lane: composer, lyricist', 'Sam Ode: '],
      'produced': [
        'Sam Ode: ',
        'Mo Reed: executive producer',
        'Li Fern: co-producer',
      ],
      'sound': ['Sam Ode: mixing', 'Jo Birch: assistant engineer'],
    });
    expect('${credits.page}', 'https://musicbrainz.org/recording/${_id(1)}');
    // The code found it, so nothing was searched by name.
    expect(asked, hasLength(2));
  });

  test('without a code it searches the plain title and its length', () async {
    final credits =
        await finder({
          'recording': {
            'recordings': [
              _recording(1, length: 320000),
              _recording(2, note: 'live, 2020-01-01'),
              _recording(3, title: 'Glass Harbor Reprise'),
              _recording(4, video: true),
              _recording(6),
              _recording(5, length: 203000, releases: 9),
              {'id': '../elsewhere', 'title': 'Glass Harbor'},
            ],
          },
          'recording/${_id(5)}': {
            'relations': [
              _by('vocal', 'Nova Lane'),
              _by('producer', 'Sam Ode'),
            ],
          },
        }).find((
          title: _song.title,
          artist: _song.artist,
          isrc: '',
          seconds: 200,
          composer: '',
        ));
    expect(
      asked.first.queryParameters['query'],
      'recording:"Glass Harbor" AND artist:"Nova Lane"',
    );
    expect(credits.recording, _id(5));
    expect(asked, hasLength(2));
  });

  test('a recording with writers alone gives way to a fuller one', () async {
    final credits = await finder({
      'isrc/AA9BQ2200061': {
        'recordings': [_recording(1), _recording(2, length: 204000)],
      },
      'recording/${_id(1)}': {
        'relations': [
          {
            'type': 'performance',
            'work': {
              'relations': [_by('writer', 'Sam Ode')],
            },
          },
        ],
      },
      'recording/${_id(2)}': {
        'relations': [_by('vocal', 'Nova Lane'), _by('producer', 'Sam Ode')],
      },
    }).find(_song);
    expect(credits.recording, _id(2));
  });

  test('the tags fill in what nobody has written down', () async {
    final none = finder({});
    expect((await none.find(_song)).isEmpty, isTrue);
    final credits = await none.find((
      title: _song.title,
      artist: _song.artist,
      isrc: _song.isrc,
      seconds: 200,
      composer: 'Sam Ode, Mo Reed',
    ));
    expect(_told(credits), {
      'performed': ['Nova Lane: ', 'Guest: '],
      'written': ['Sam Ode: ', 'Mo Reed: '],
    });
    expect(credits.page, isNull);
  });

  test('a busy answer is asked again, another failure is told', () async {
    http.Response busy() => _json({'error': 'busy'}, 503);
    final found = finder({
      'isrc/AA9BQ2200061': [
        busy(),
        busy(),
        _json({
          'recordings': [_recording(1)],
        }),
      ],
      'recording/${_id(1)}': {
        'relations': [_by('vocal', 'Nova Lane'), _by('producer', 'Sam Ode')],
      },
    });
    expect((await found.find(_song)).isEmpty, isFalse);
    // It is known now.
    final asks = asked.length;
    await found.find(_song);
    expect(asked, hasLength(asks));

    // Half of it is better than none, and the rest is asked for again.
    final half = finder({
      'isrc/AA9BQ2200061': {
        'recordings': [_recording(1), _recording(2)],
      },
      'recording/${_id(1)}': {
        'relations': [_by('vocal', 'Nova Lane')],
      },
      'recording/${_id(2)}': [
        _json({'error': 'broken'}, 500),
        _json({
          'relations': [_by('vocal', 'Nova Lane'), _by('producer', 'Sam Ode')],
        }),
      ],
    });
    expect((await half.find(_song)).recording, _id(1));
    expect((await half.find(_song)).recording, _id(2));

    final down = finder({
      'isrc/AA9BQ2200061': [
        for (var i = 0; i < 6; i++) busy(),
        _json({'error': 'broken'}, 500),
      ],
    });
    final failure = throwsA(isA<PodcastDirectoryException>());
    await expectLater(down.find(_song), failure);
    await expectLater(down.find(_song), failure);
  });

  test('another service adds who and what is missing', () {
    const people = SongCredits(
      recording: 'id',
      groups: {
        CreditGroup.written: [
          CreditedPerson('Bo', []),
          CreditedPerson('Cy', ['composer']),
        ],
      },
    );
    final more = people.withMore('Example', const {
      CreditGroup.performed: [
        CreditedPerson('Ann', ['main artist']),
      ],
      CreditGroup.written: [
        CreditedPerson('BO', ['lyricist']),
        CreditedPerson('cy', ['writer']),
        CreditedPerson('Di', []),
      ],
      CreditGroup.sound: [],
    });
    expect(_told(more), {
      'performed': ['Ann: main artist'],
      'written': ['BO: lyricist', 'Cy: composer', 'Di: '],
    });
    expect(more.recording, 'id');
    expect(more.sources, {'Example'});
    expect(identical(people.withMore('Example', const {}), people), isTrue);
  });

  test('either of two sources is enough', () async {
    var answers = true;
    Object? failure;
    ProviderContainer open() {
      final container = ProviderContainer(
        overrides: [
          songCreditsFinderProvider.overrideWithValue(
            SongCreditsFinder(
              pause: Duration.zero,
              client: MockClient((_) async => throw http.ClientException('no')),
            ),
          ),
          linkedCreditsProvider.overrideWithValue(
            (_) async => answers
                ? const {
                    CreditGroup.performed: [CreditedPerson('Ann', [])],
                  }
                : const {},
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Future<SongCredits> read() async {
      final container = open();
      final listening = container.listen(
        songCreditsProvider(_song).future,
        (_, _) {},
      );
      return listening.read();
    }

    expect(_told(await read()), {
      'performed': ['Ann: '],
    });
    answers = false;
    try {
      await read();
    } on Object catch (error) {
      failure = error;
    }
    expect(failure, isA<PodcastDirectoryException>());
  });
}
