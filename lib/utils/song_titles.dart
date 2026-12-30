final _guests = RegExp(
  r'\s*[(\[]\s*(?:feat|ft|featuring|with)\b[^)\]]*[)\]]'
  r'|\s+(?:feat|ft|featuring)\b.*$',
  caseSensitive: false,
);
final _edition = RegExp(
  r'\s*[(\[][^)\]]*\bremaster(?:ed)?\b[^)\]]*[)\]]'
  r'|\s+-\s+[^-]*\bremaster(?:ed)?\b.*$',
  caseSensitive: false,
);
final _parted = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// [title] without its guests and the year of its remaster, which open
/// databases do not keep in it.
String plainSongTitle(String title) {
  final plain = title.replaceAll(_guests, '').replaceAll(_edition, '').trim();
  return plain.isEmpty ? title.trim() : plain;
}

/// The letters and numbers of [text], for comparing names written with
/// other signs.
String nameWords(String text) =>
    text.toLowerCase().replaceAll(_parted, ' ').trim();
