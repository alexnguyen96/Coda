import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/player_page/page_rules.dart';
import 'package:mornye/services/spotify_connect/spotify_page_rules.dart';

/// Runs [test] after the script of the page, as a browser would. It answers
/// with what [test] returns.
Object? _run(String test) {
  final result = Process.runSync('node', [
    '-e',
    '''
const window = globalThis;
class HTMLMediaElement { constructor() { this.muted = false; this.plays = 0; } play() { this.plays++; } }
globalThis.HTMLMediaElement = HTMLMediaElement;
const read = JSON.parse;
// Reads by itself, as a browser's does.
globalThis.Response = class { constructor(text) { this.text = text; } async json() { return read(this.text); } };
${spotifyPageRules.script}
(async () => { $test })().then((it) => console.log(JSON.stringify(it)));
''',
  ]);
  expect(result.stderr, isEmpty);
  return jsonDecode(result.stdout as String);
}

bool get _hasNode {
  try {
    return Process.runSync('node', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// A plan of songs (S) and advertisements (A) that follow one another.
String _plan(String songs, {bool ends = false}) => jsonEncode({
  'tracks': [
    {
      'content_type': 'TRACK',
      'metadata': {'uri': 'spotify:track:one'},
    },
    {
      'content_type': 'AD',
      'metadata': {'uri': 'spotify:ad:one'},
    },
  ],
  'states': [
    for (final (index, kind) in songs.split('').indexed)
      {
        'track': kind == 'A' ? 1 : 0,
        'transitions': {
          if (!ends || index + 1 < songs.length)
            'advance': {'state_index': (index + 1) % songs.length},
        },
      },
  ],
});

const _ways =
    'plan.states.map((s) => s.transitions.advance ? s.transitions.advance.state_index : -1)';

void main() {
  group('the script of the page', skip: _hasNode ? null : 'needs node', () {
    test('leads around advertisements in answers and messages', () {
      expect(
        _run('''
          const plan = JSON.parse(${jsonEncode('{"state_machine":${_plan('SAAS')}}')}).state_machine;
          return $_ways;
        '''),
        [3, 3, 3, 0],
      );
      expect(
        _run('''
          const answer = await new Response(${jsonEncode('{"state_machine":${_plan('SAS')}}')}).json();
          const plan = answer.state_machine;
          return $_ways;
        '''),
        [2, 2, 0],
      );
      expect(
        _run('''
          const text = ${jsonEncode('{"payloads":[null,{"state_machine":${_plan('SAS')}}]}')};
          const plan = JSON.parse(text).payloads[1].state_machine;
          return $_ways;
        '''),
        [2, 2, 0],
      );
    });

    test('leaves a plan alone that has no way around', () {
      for (final (songs, ends, ways) in [
        ('SS', false, [1, 0]),
        ('SA', true, [1, -1]),
        ('AAA', false, [1, 2, 0]),
      ]) {
        expect(
          _run('''
            const plan = JSON.parse(${jsonEncode('{"state_machine":${_plan(songs, ends: ends)}}')}).state_machine;
            return $_ways;
          '''),
          ways,
          reason: songs,
        );
      }
    });

    test('other answers come through as they are', () {
      expect(
        _run('''
          return [
            JSON.parse('null'), JSON.parse('[1]'), JSON.parse('{"a":2}', (k, v) => k === 'a' ? 3 : v),
            JSON.parse('{"state_machine":{"states":[null],"tracks":[]}}'),
            await new Response('{"payloads":"x"}').json(),
          ];
        '''),
        [
          null,
          [1],
          {'a': 3},
          {
            'state_machine': {
              'states': [null],
              'tracks': <Object?>[],
            },
          },
          {'payloads': 'x'},
        ],
      );
    });

    test('silences what plays and what starts meanwhile', () {
      expect(
        _run('''
          const one = new HTMLMediaElement(), two = new HTMLMediaElement();
          one.play();
          const said = eval(${jsonEncode(hushCall(true))});
          two.play();
          const during = [one.muted, two.muted, one.plays, two.plays];
          eval(${jsonEncode(hushCall(false))});
          return [said, ...during, one.muted, two.muted];
        '''),
        ['done', true, true, 1, 1, false, false],
      );
    });
  });
}
