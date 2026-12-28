/// The place of a station on a radio's dial, as its name tells it.
typedef RadioFrequency = ({String number, String band, String text});

final _fm = RegExp(
  r'(?<![\d.,])(\d{2,3})(?:[.,](\d{1,2}))?\s*(fm|mhz)?(?![\d.,]*\d)',
  caseSensitive: false,
);
final _am = RegExp(r'(?<![\d.,])(\d{3,4})\s*(am|khz)\b', caseSensitive: false);

/// Reads "98.8 FM" out of "Kiss 98.8 FM". Null when [name] holds no number
/// a radio could be turned to: a year or a "Top 40" is not one.
RadioFrequency? radioFrequencyOf(String name) {
  for (final match in _fm.allMatches(name)) {
    final whole = int.parse(match[1]!);
    final part = match[2];
    // Without a decimal only the band's name makes it a frequency.
    if (part == null && match[3] == null) continue;
    if (whole < 87 || whole > 108) continue;
    return (
      number: part == null ? '$whole' : '$whole.$part',
      band: 'FM',
      text: match[0]!,
    );
  }
  for (final match in _am.allMatches(name)) {
    final number = int.parse(match[1]!);
    if (number < 520 || number > 1710) continue;
    return (number: '$number', band: 'AM', text: match[0]!);
  }
  return null;
}

/// [name] without the [frequency] shown beside it, or whole when nothing
/// else is in it.
String radioNameWithout(String name, RadioFrequency frequency) {
  final rest = name
      .replaceFirst(frequency.text, ' ')
      .replaceAll(RegExp(r'\(\s*\)|\[\s*\]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s\-|:,/]+|[\s\-|:,/]+$'), '');
  return rest.isEmpty ? name : rest;
}
