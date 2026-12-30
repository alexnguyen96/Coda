import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/services/lyrics_ai_client.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_web_translator.dart';

const _config = LyricsAiConfig(provider: LyricsAiProvider.web, model: '');

const _page =
    '<html><script>IG:"GROUP"</script><div data-iid="translator.1"></div>'
    '<script>params_AbusePreventionHelper = [17,"token",3600000];</script>';

/// Answers as each translator does, with [translate] as its dictionary.
/// The sites in [down] fail; [asked] notes who got which text.
MockClient _sites(
  String Function(String text) translate, {
  Set<String> down = const {},
  List<(String site, String text, String to)>? asked,
}) => MockClient((request) async {
  http.Response answer(Object? json) => http.Response.bytes(
    utf8.encode(jsonEncode(json)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  final host = request.url.host;
  if (host == 'www.bing.com' && request.method == 'GET') {
    return http.Response(_page, down.contains('bing') ? 503 : 200);
  }
  final form = request.bodyFields;
  final query = request.url.queryParameters;
  switch (host) {
    case 'www.bing.com':
      asked?.add(('bing', form['text']!, form['to']!));
      expect(form['token'], 'token');
      expect(form['key'], '17');
      expect(query['IG'], 'GROUP');
      expect(query['IID'], startsWith('translator.1.'));
      if (down.contains('bing answers')) {
        return answer({'statusCode': 400, 'errorMessage': ''});
      }
      return answer([
        {
          'translations': [
            {'text': translate(form['text']!), 'to': form['to']},
          ],
        },
      ]);
    case 'translate.googleapis.com':
      asked?.add(('google', form['q']!, query['tl']!));
      if (down.contains('google')) return http.Response('', 429);
      return answer([
        [
          for (final line in const LineSplitter().convert(form['q']!))
            ['${translate(line)}\n', line],
        ],
        null,
        'ja',
      ]);
    case 'translate.yandex.net':
      asked?.add(('yandex', form['text']!, query['lang']!));
      if (down.contains('yandex')) throw http.ClientException('unreachable');
      return answer({
        'code': 200,
        'text': [translate(form['text']!)],
      });
  }
  fail('unexpected request to $host');
});

LyricsWebTranslator _translator(http.Client client, {String to = 'en'}) =>
    lyricsTranslationClient(_config, language: to, client: client)
        as LyricsWebTranslator;

const _items = [
  LyricsAiItem(3, 'one'),
  LyricsAiItem(5, 'two'),
  LyricsAiItem(8, 'three'),
];

Map<int, String> _texts(Map<int, LyricsAiLine> lines) => {
  for (final MapEntry(:key, :value) in lines.entries) key: value.text,
};

void main() {
  test('lines come back in their places from the first translator', () async {
    final asked = <(String, String, String)>[];
    final translator = _translator(
      _sites((text) => text.toUpperCase(), asked: asked),
      to: 'pt-BR',
    );
    expect(_texts(await translator.translate(_items)), {
      3: 'ONE',
      5: 'TWO',
      8: 'THREE',
    });
    expect(asked, [('bing', 'one\ntwo\nthree', 'pt')]);
  });

  test('a translator that fails is replaced for the rest of the job', () async {
    final asked = <(String, String, String)>[];
    final translator = _translator(
      _sites(
        (text) => text.toUpperCase(),
        down: {'bing answers', 'google'},
        asked: asked,
      ),
      to: 'zh-Hans',
    );
    await translator.translate(_items);
    expect(_texts(await translator.translate(_items))[8], 'THREE');
    expect(asked.map((call) => (call.$1, call.$3)), [
      ('bing', 'zh-Hans'),
      ('google', 'zh-CN'),
      ('yandex', 'zh'),
      ('yandex', 'zh'),
    ]);
  });

  test('says what went wrong when none of them answers', () {
    final translator = _translator(
      _sites((text) => text, down: {'bing', 'google', 'yandex'}),
    );
    expect(
      translator.translate(_items),
      throwsA(
        isA<LyricsAiException>()
            .having((error) => error.kind, 'kind', LyricsAiErrorKind.network)
            .having((error) => error.fatal, 'fatal', isTrue),
      ),
    );
  });

  test(
    'lines that ran together are asked for again, fewer at a time',
    () async {
      final asked = <(String, String, String)>[];
      final translator = _translator(
        _sites(
          (text) => text.toUpperCase().replaceAll('ONE\nTWO', 'ONE TWO'),
          asked: asked,
        ),
      );
      expect(_texts(await translator.translate(_items)), {
        3: 'ONE',
        5: 'TWO',
        8: 'THREE',
      });
      expect(asked.length, lessThan(5));
    },
  );

  test('no request carries more than a translator takes', () async {
    final asked = <(String, String, String)>[];
    final translator = _translator(_sites((text) => text, asked: asked));
    final items = [
      for (var i = 0; i < 60; i++) LyricsAiItem(i, 'line $i ${'x' * 60}'),
    ];
    expect(await translator.translate(items), hasLength(60));
    expect(asked.length, greaterThan(1));
    for (final (_, text, _) in asked) {
      expect(text.length, lessThan(1000));
    }
  });

  test('a whole song translates through the usual job', () async {
    final result = await LyricsTranslator(
      _translator(_sites((text) => text.toUpperCase(), down: {'bing'})),
    ).translate(['one', 'two'], systemPrompt: 'unused');
    expect(result.translations, ['ONE', 'TWO']);
    expect(result.missing, 0);
  });

  test('needs no key and no model, and asks for neither extra', () {
    const settings = AppSettings(
      lyricsAiProvider: 'web',
      lyricsRomanize: true,
      lyricsAiRomanize: true,
      lyricsAiWordSync: true,
    );
    expect(LyricsAiProvider.fromId('web').requiresKey, isFalse);
    expect(lyricsAiReady(settings, ''), isTrue);
    expect(
      lyricsAiReady(settings.copyWith(lyricsAiProvider: 'openai'), ''),
      isFalse,
    );
  });
}
