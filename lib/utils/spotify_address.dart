import 'package:mornye/models/track.dart';

final _address = RegExp(
  r'^(?:spotify:|https://open\.spotify\.com/(?:intl-[a-z]+/)?)'
  r'(track|album|playlist|artist)[:/]([0-9A-Za-z]{22})(?:[/?#].*)?$',
);

/// What Spotify calls the thing at [text], an address of its site or its own
/// kind of address, as in `spotify:album:...`. Null for any other text.
String? spotifyUriIn(String? text) {
  final match = _address.firstMatch(text?.trim() ?? '');
  return match == null ? null : 'spotify:${match[1]}:${match[2]}';
}

/// What Spotify calls [track] when that came from there.
String? spotifyUriOf(Track track) =>
    spotifyUriIn(track.id) ?? spotifyUriIn(track.externalUrl);
