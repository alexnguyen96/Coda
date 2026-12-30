import 'dart:ui';

/// What the page of an extension may load: over https from the [hosts] its
/// manifest names, and nothing else. It cannot show other sites or send forms.
String extensionPagePolicy(Iterable<String> hosts) {
  final sources = [
    for (final host in hosts.map((host) => host.trim().toLowerCase()))
      if (host == '*') 'https:' else if (_host.hasMatch(host)) 'https://$host',
  ].join(' ');
  final loads = sources.isEmpty ? "'none'" : sources;
  final kept = 'data: blob: $sources'.trim();
  return [
    "default-src 'none'",
    "script-src 'unsafe-inline'",
    "style-src 'unsafe-inline' $sources".trim(),
    'img-src $kept',
    'font-src $kept',
    'media-src $kept',
    'connect-src $loads',
    "form-action 'none'",
    "base-uri 'none'",
  ].join('; ');
}

final _host = RegExp(r'^(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)*$');

/// The whole document around the [html] of an extension's page. The app's
/// colors are in variables, and `CodaPage` is its only way out.
String extensionPageDocument({
  required String html,
  required Iterable<String> hosts,
  required String language,
  required bool dark,
  required Map<String, Color> colors,
}) {
  final variables = [
    for (final MapEntry(:key, :value) in colors.entries)
      '--coda-$key:${_css(value)}',
  ].join(';');
  return '<!doctype html><html lang="${_attribute(language)}"><head>'
      '<meta charset="utf-8">'
      '<meta http-equiv="Content-Security-Policy" '
      'content="${_attribute(extensionPagePolicy(hosts))}">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<style>:root{color-scheme:${dark ? 'dark' : 'light'};$variables}'
      'body{margin:0;padding:16px;background:var(--coda-background);'
      'color:var(--coda-text);font-family:system-ui,sans-serif}'
      'a{color:var(--coda-accent)}</style>'
      '<script>$_bridge</script></head><body>$html</body></html>';
}

const _bridge =
    '(()=>{const android=window.CodaPageHost,'
    'apple=window.webkit?.messageHandlers?.codaPage;'
    'window.CodaPage=Object.freeze({'
    'postMessage(data){'
    'const text=JSON.stringify(data===undefined?null:data);'
    'if(android)android.post(text);else apple?.postMessage(text);},'
    'receive(data){'
    "window.dispatchEvent(new MessageEvent('message',{data}));}"
    '});})()';

String _css(Color color) {
  final value = color.toARGB32();
  final rgb = (value & 0xffffff).toRadixString(16).padLeft(6, '0');
  final alpha = (value >>> 24).toRadixString(16).padLeft(2, '0');
  return '#$rgb$alpha';
}

String _attribute(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;');
