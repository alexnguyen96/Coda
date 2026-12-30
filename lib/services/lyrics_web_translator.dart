import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mornye/services/lyrics_ai_client.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('LyricsWebTranslator');

/// The client that translates into [language], a code of
/// `lyricsTranslationLanguages`, with the provider [config] names.
LyricsAiClient lyricsTranslationClient(
  LyricsAiConfig config, {
  required String language,
  http.Client? client,
  Duration? timeout,
}) => config.provider.usesModel
    ? LyricsAiClient(
        config,
        client: client,
        timeout: timeout ?? const Duration(seconds: 90),
      )
    : LyricsWebTranslator(config, language: language, client: client);

/// Translates with the public translators of the web, which take no key and
/// no account. They are asked one after the other; one that fails is left
/// alone for the rest of the job.
class LyricsWebTranslator extends LyricsAiClient {
  LyricsWebTranslator(super.config, {required this.language, super.client})
    : super(timeout: const Duration(seconds: 15));

  final String language;
  final _failed = <_Site>{};
  LyricsAiException? _failure;

  /// The characters one request carries; the strictest of them takes 1000.
  static const maxChars = 900;

  @override
  Future<Map<int, LyricsAiLine>> translate(
    List<LyricsAiItem> items, {
    String systemPrompt = '',
    List<String> context = const [],
  }) async {
    final lines = <int, LyricsAiLine>{};
    var part = <LyricsAiItem>[];
    var size = 0;
    for (final item in items) {
      if (part.isNotEmpty && size + item.text.length > maxChars) {
        lines.addAll(await _translate(part));
        part = [];
        size = 0;
      }
      part.add(item);
      size += item.text.length + 1;
    }
    if (part.isNotEmpty) lines.addAll(await _translate(part));
    return lines;
  }

  Future<Map<int, LyricsAiLine>> _translate(List<LyricsAiItem> items) async {
    final text = [for (final item in items) item.text].join('\n');
    for (final site in _Site.values) {
      if (_failed.contains(site)) continue;
      final String answer;
      try {
        answer = await switch (site) {
          _Site.bing => _bing(text),
          _Site.google => _google(text),
          _Site.yandex => _yandex(text),
        };
      } on LyricsAiException catch (error) {
        _log.d('${site.name} did not translate: $error');
        _failed.add(site);
        _failure = error;
        continue;
      }
      final lines = [for (final line in answer.split('\n')) line.trim()];
      if (items.length == 1) {
        final line = lines.where((line) => line.isNotEmpty).join(' ');
        return line.isEmpty ? const {} : {items.single.id: _line(line)};
      }
      if (lines.length == items.length && !lines.contains('')) {
        return {
          for (final (index, item) in items.indexed)
            item.id: _line(lines[index]),
        };
      }
      // Lines ran together or apart, so nobody knows which is which. Fewer
      // at a time come back in their places.
      final half = items.length ~/ 2;
      return {
        ...await _translate(items.sublist(0, half)),
        ...await _translate(items.sublist(half)),
      };
    }
    throw _failure ?? const LyricsAiException(LyricsAiErrorKind.service);
  }

  static LyricsAiLine _line(String text) => (
    text: text,
    romanization: null,
    alignment: const [],
    romanizationAlignment: const [],
  );

  Future<String> _bing(String text) async {
    var page = _BingPage.current;
    if (page == null || !DateTime.now().isBefore(page.expires)) {
      final html = await _read(
        () => httpClient.get(_BingPage.address, headers: _browser),
      );
      page = _BingPage.current = _BingPage.parse(html, DateTime.now());
      if (page == null) throw _unreadable;
    }
    final answer = _json(
      await _post(
        Uri.parse(
          'https://www.bing.com/ttranslatev3?isVertical=1'
          '&IG=${Uri.encodeQueryComponent(page.group)}'
          '&IID=${Uri.encodeQueryComponent(page.instance)}.${++page.asked}',
        ),
        {
          'fromLang': 'auto-detect',
          'to': switch (language) {
            'pt-BR' => 'pt',
            'es-419' => 'es',
            'sr' => 'sr-Cyrl',
            _ => language,
          },
          'text': text,
          'token': page.token,
          'key': page.key,
        },
        {'Referer': '${_BingPage.address}'},
      ),
    );
    if (answer case [
      {'translations': [{'text': final String text}, ...]},
      ...,
    ]) {
      return text;
    }
    // A page it no longer accepts, or a language it does not have.
    _BingPage.current = null;
    throw _unreadable;
  }

  Future<String> _google(String text) async {
    final answer = _json(
      await _post(
        Uri.https('translate.googleapis.com', '/translate_a/single', {
          'client': 'gtx',
          'sl': 'auto',
          'tl': switch (language) {
            'zh-Hans' => 'zh-CN',
            'zh-Hant' => 'zh-TW',
            'nb' => 'no',
            'fil' => 'tl',
            _ => language,
          },
          'dt': 't',
        }),
        {'q': text},
      ),
    );
    if (answer case [final List<Object?> sentences, ...]) {
      return [
        for (final sentence in sentences)
          if (sentence case [final String text, ...]) text,
      ].join();
    }
    throw _unreadable;
  }

  Future<String> _yandex(String text) async {
    final base = language.split('-').first;
    final answer = _json(
      await _post(
        Uri.https('translate.yandex.net', '/api/v1/tr.json/translate', {
          'srv': 'browser_video_translation',
          'lang': switch (base) {
            'nb' => 'no',
            'fil' => 'tl',
            _ => base,
          },
        }),
        {'text': text},
      ),
    );
    if (answer case {'text': [final String text, ...]}) return text;
    throw _unreadable;
  }

  Future<String> _post(
    Uri uri,
    Map<String, String> form, [
    Map<String, String> headers = const {},
  ]) => _read(
    () => httpClient.post(uri, headers: {..._browser, ...headers}, body: form),
  );

  Future<String> _read(Future<http.Response> Function() call) async {
    final response = await send(call);
    if (response.statusCode == 200) {
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    }
    throw LyricsAiException(
      response.statusCode == 429
          ? LyricsAiErrorKind.rateLimited
          : LyricsAiErrorKind.service,
      detail: 'HTTP ${response.statusCode}',
    );
  }

  static Object? _json(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      throw _unreadable;
    }
  }

  static const _unreadable = LyricsAiException(
    LyricsAiErrorKind.service,
    detail: 'unreadable answer',
  );

  static const _browser = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36',
  };
}

/// In the order they are asked: the first gives the most natural lines.
enum _Site { bing, google, yandex }

/// What the page of Bing's translator hands to its own requests.
class _BingPage {
  _BingPage(this.group, this.instance, this.key, this.token, this.expires);

  static final address = Uri.parse('https://www.bing.com/translator');

  /// Shared by the songs of a session, for as long as Bing accepts it.
  static _BingPage? current;

  static final _group = RegExp('IG:"([^"]+)"');
  static final _instance = RegExp('data-iid="([^"]+)"');
  static final _token = RegExp(
    r'params_AbusePreventionHelper\s*=\s*\[(\d+),"([^"]+)",(\d+)\]',
  );

  final String group;
  final String instance;
  final String key;
  final String token;
  final DateTime expires;
  int asked = 0;

  static _BingPage? parse(String html, DateTime now) {
    final group = _group.firstMatch(html);
    final token = _token.firstMatch(html);
    if (group == null || token == null) return null;
    final life = Duration(milliseconds: int.tryParse(token[3]!) ?? 0);
    return _BingPage(
      group[1]!,
      _instance.firstMatch(html)?[1] ?? 'translator.5023',
      token[1]!,
      token[2]!,
      now.add(life - const Duration(minutes: 1)),
    );
  }
}
