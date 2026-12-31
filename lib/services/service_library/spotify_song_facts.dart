part of 'spotify_library_client.dart';

/// Reads what Spotify's own apps show besides songs and the library.
extension SpotifySongFacts on SpotifyLibraryClient {
  /// The people Spotify names for the song at [uri].
  Future<Map<CreditGroup, List<CreditedPerson>>> creditsOf(String uri) async {
    final Map<String, dynamic> answer;
    try {
      answer = await _read(
        '/track-credits-view/v0/experimental/${uri.split(':').last}/credits',
      );
    } on ServiceException catch (error) {
      if (error.status == 404) return const {};
      rethrow;
    }
    final groups = <CreditGroup, List<CreditedPerson>>{};
    for (final role in serviceRows(answer['roleCredits'])) {
      final group = switch (_text(role['roleTitle']).toLowerCase()) {
        'performers' || 'performer' || 'artists' => CreditGroup.performed,
        'writers' || 'writer' => CreditGroup.written,
        'producers' || 'producer' => CreditGroup.produced,
        _ => CreditGroup.sound,
      };
      for (final person in serviceRows(role['artists'])) {
        final name = _text(person['name']);
        if (name.isEmpty) continue;
        (groups[group] ??= []).add(
          CreditedPerson(name, [
            if (person['subroles'] case final List<dynamic> roles)
              for (final role in roles)
                if (_text(role) case final role when role.isNotEmpty) role,
          ]),
        );
      }
    }
    return groups;
  }
}
