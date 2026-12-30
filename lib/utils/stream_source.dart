const _prefix = 'stream://track/';

/// Whether [source] names a song that streams from an extension.
bool isStreamSource(String? source) => source?.startsWith(_prefix) ?? false;

/// The stable name of the song [trackId], both the id and the source of its
/// queue entries. [extensionId] is empty for a song no extension owns. Both
/// are percent-encoded, so an id may hold `/`, `:` or `#`. The address the
/// song streams from is found each time and never part of it.
String streamSource({required String extensionId, required String trackId}) =>
    '$_prefix${Uri.encodeComponent(extensionId)}/'
    '${Uri.encodeComponent(trackId)}';

/// The ids in [source]; null when it is not a [streamSource].
({String extensionId, String trackId})? parseStreamSource(String source) {
  if (!isStreamSource(source)) return null;
  final rest = source.substring(_prefix.length);
  final slash = rest.indexOf('/');
  if (slash < 0 || slash + 1 == rest.length) return null;
  try {
    return (
      extensionId: Uri.decodeComponent(rest.substring(0, slash)),
      trackId: Uri.decodeComponent(rest.substring(slash + 1)),
    );
  } on ArgumentError {
    return null;
  }
}
