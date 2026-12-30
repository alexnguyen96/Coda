import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/utils/extension_page_document.dart';

String _document({List<String> hosts = const [], String html = '<p>Hi</p>'}) =>
    extensionPageDocument(
      html: html,
      hosts: hosts,
      language: 'de"><script>',
      dark: true,
      colors: const {
        'background': Color(0xff102030),
        'text': Color(0x80ffffff),
      },
    );

void main() {
  test('a page loads only from the hosts of its extension', () {
    expect(
      extensionPagePolicy(['API.example.invalid', '*.example.org']),
      "default-src 'none'; "
      "script-src 'unsafe-inline'; "
      "style-src 'unsafe-inline' https://api.example.invalid "
      'https://*.example.org; '
      'img-src data: blob: https://api.example.invalid https://*.example.org; '
      'font-src data: blob: https://api.example.invalid '
      'https://*.example.org; '
      'media-src data: blob: https://api.example.invalid '
      'https://*.example.org; '
      'connect-src https://api.example.invalid https://*.example.org; '
      "form-action 'none'; base-uri 'none'",
    );
    expect(extensionPagePolicy(const []), contains("connect-src 'none'"));
    expect(extensionPagePolicy(['*']), contains('connect-src https:;'));
  });

  test('a host cannot change the policy', () {
    expect(
      extensionPagePolicy([
        "a.invalid; script-src *",
        "'unsafe-eval'",
        'a.invalid https://b.invalid',
        'http://a.invalid',
        '*.',
        '',
      ]),
      extensionPagePolicy(const []),
    );
  });

  test('the policy stands before everything the extension wrote', () {
    final document = _document(html: '<head><meta charset="x"></head>Hi');
    final policy = document.indexOf('Content-Security-Policy');
    expect(policy, isPositive);
    expect(document.indexOf('<script>'), greaterThan(policy));
    expect(document.indexOf('<head><meta charset="x">'), greaterThan(policy));
    expect(document, contains('<html lang="de&quot;>&lt;script>">'));
    expect(document, contains('color-scheme:dark'));
    expect(document, contains('--coda-background:#102030ff'));
    expect(document, contains('--coda-text:#ffffff80'));
    expect(document, contains('window.CodaPage'));
  });
}
