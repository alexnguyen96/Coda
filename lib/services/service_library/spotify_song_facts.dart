part of 'spotify_library_client.dart';

/// Reads what Spotify's own apps show besides songs and the library.
extension SpotifySongFacts on SpotifyLibraryClient {
  /// The moving kinds of a Canvas, where 0 is a still and 4 a GIF.
  static const _videos = {1, 2, 3};

  /// The short silent video the artist gave the song at [uri], if any.
  Future<Uri?> canvasOf(String uri) async {
    final canvas = (await _aboutMany(_Kind.canvas, [uri]))[uri];
    if (canvas == null || !_videos.contains(canvas.number(4))) return null;
    final address = Uri.tryParse(canvas.text(2));
    return address != null && address.isScheme('https') ? address : null;
  }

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

  /// What the people the account follows played last, the newest first. Only
  /// those who share it are listed.
  Future<List<FriendListen>> friends() async {
    final answer = await _read('/presence-view/v1/buddylist');
    return [
      for (final row in serviceRows(answer['friends']))
        ?switch (row) {
          {
            'timestamp': final num at,
            'user':
                {'uri': final String person} &&
                final Map<dynamic, dynamic> user,
            'track':
                {'uri': final String uri, 'name': final String song} &&
                final Map<dynamic, dynamic> track,
          }
              when song.isNotEmpty =>
            FriendListen(
              id: person,
              name: _text(user['name']).isEmpty
                  ? Uri.decodeComponent(person.split(':').last)
                  : _text(user['name']),
              picture: _secure(user['imageUrl']),
              from: _nameIn(track['context']),
              at: DateTime.fromMillisecondsSinceEpoch(at.toInt(), isUtc: true),
              song: Track(
                id: uri,
                name: song,
                artistName: _nameIn(track['artist']),
                albumName: _nameIn(track['album']),
                coverUrl: _secure(track['imageUrl']),
                duration: 0,
              ),
            ),
          _ => null,
        },
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  static String _nameIn(Object? thing) =>
      thing is Map ? _text(thing['name']) : '';

  /// Some of its pictures still have an old address.
  static String? _secure(Object? address) {
    final uri = Uri.tryParse(_text(address));
    return uri == null || !uri.hasAuthority
        ? null
        : '${uri.replace(scheme: 'https')}';
  }
}
