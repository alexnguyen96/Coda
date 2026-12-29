/// What an artist's release is: `album`, `single`, `ep`, `compilation`, or
/// what else a source calls it.
///
/// Some sources call everything an album. Its name often says more, as in
/// "Blue - Single", and so does its length: hardly anything of up to four
/// songs has come out as an album since records gave way to discs. Longer
/// ones stay what their source says.
String releaseKind({
  required String type,
  required String name,
  int songs = 0,
  String date = '',
}) {
  final said = type.trim().toLowerCase();
  if (said.isNotEmpty && said != 'album') return said;
  final title = name.trim();
  if (_single.hasMatch(title)) return 'single';
  if (_ep.hasMatch(title)) return 'ep';
  if (songs <= 0 || songs > 4 || _mix.hasMatch(title)) return 'album';
  final year = date.length < 4 ? null : int.tryParse(date.substring(0, 4));
  if (year != null && year < _discs) return 'album';
  return songs < 4 ? 'single' : 'ep';
}

/// Two sides of a record hold few long songs; a disc has room for more.
const _discs = 1990;

final _single = RegExp(r'\s[-\u2013\u2014]\s*single$', caseSensitive: false);
final _ep = RegExp(r'(\s[-\u2013\u2014]\s*[Ee][Pp]|\sE\.?P\.?)$');

/// An hour of a DJ can be a single song.
final _mix = RegExp(r'\bDJ[ -]Mix\b', caseSensitive: false);
