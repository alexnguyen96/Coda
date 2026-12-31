/// Speakers that get their songs by name and fetch them themselves. They
/// answer like the platform's sender for receivers, see `CastTransport`.
abstract interface class SongSpeakers {
  /// Why a song was no good, in the message of the error: the service does
  /// not have it.
  static const notFound = 'SPEAKER_SONG_NOT_FOUND';

  /// How many of the next songs are named with one.
  static const songsAhead = 20;

  /// Marks the devices of this kind, whose ids start with it and a colon.
  String get speakerKind;

  /// Whether there may be any.
  bool get offered;
  bool get connected;

  /// Session snapshots and lists of devices, as a receiver's come.
  Stream<Map<Object?, Object?>> get events;

  Future<Object?> invoke(String method, Map<String, Object?> given);
}
