part of 'spotify_library_client.dart';

/// Makes and joins Blends as Spotify's own apps do.
class SpotifyBlends {
  const SpotifyBlends._(this._client);

  final SpotifyLibraryClient _client;

  Future<Map<String, dynamic>> _do(
    String method,
    String path, [
    Object? body,
  ]) async {
    final response = await _client._ask(
      method,
      path,
      body: body == null ? null : utf8.encode(jsonEncode(body)),
      // A second one would make a second invitation.
      attempts: method == 'GET' ? 4 : 1,
    );
    return response.bodyBytes.isEmpty ? const {} : ServiceHttp.json(response);
  }

  /// Makes an invitation. The Blend comes to be once someone joins.
  Future<Uri> invite() async {
    final made = await _do('POST', '/blend-invitation/v1/generate');
    return _link(made['invite']) ??
        (throw const ServiceException(ServiceProblem.unexpected));
  }

  Future<BlendInvitation> invitation(String id) async {
    final page = await _do('GET', '/blend-invitation/v3/view-invitation/$id');
    return (
      standing: switch (page['page_type']) {
        'PENDING_INVITATION' => BlendStanding.waiting,
        'READY_TO_JOIN_EMPTY_BLEND' ||
        'READY_TO_JOIN_ALREADY_CREATED_BLEND' => BlendStanding.open,
        'MAX_MEMBERS' => BlendStanding.full,
        'ALREADY_JOINED' => BlendStanding.joined,
        _ => BlendStanding.ended,
      },
      title: _text(page['title']),
      about: _text(page['subtitle']),
      // Who sent it stands apart from those who have joined.
      members: [
        ...{
          for (final person in [page['recipient'], ..._list(page['members'])])
            ?_member(person),
        },
      ],
      playlist: _playlist(page['playlist_uri']),
    );
  }

  /// Joins, and tells the id of the playlist.
  Future<String> join(String id) async {
    final joined = await _do('PUT', '/blend-invitation/v2/join/$id');
    return _playlist(joined['playlist_uri']) ??
        (throw const ServiceException(ServiceProblem.unexpected));
  }

  Future<BlendGroup> group(String playlist) async {
    final group = await _do(
      'GET',
      '/blend-invitation/v3/get-invitation/$playlist',
    );
    var match = '';
    try {
      final stories = await _do(
        'GET',
        '/blend-invitation/v3/data-stories/$playlist',
      );
      if (stories['intro_story'] case final Map<String, dynamic> intro) {
        match = [
          for (final part in const ['title1', 'subtitle1'])
            if (intro[part] case {'text': final String text}) text.trim(),
        ].where((text) => text.isNotEmpty).join('\n');
      }
    } on ServiceException catch (error) {
      // A new Blend has none yet.
      if (!error.problem.passing) rethrow;
    }
    return (
      members: [for (final person in _list(group['members'])) ?_member(person)],
      link: _link(group['invitation_link']),
      match: match,
    );
  }

  Future<void> rename(String playlist, String name) =>
      _do('PUT', '/blend-writer/v1/rename/$playlist', {'name': name});

  Future<void> leave(String playlist) => _do(
    'PUT',
    '/blend-invitation/v1/leave',
    {'playlist_uri': 'spotify:playlist:$playlist'},
  );

  static List<Object?> _list(Object? value) => value is List ? value : const [];

  static BlendMember? _member(Object? person) {
    if (person is! Map) return null;
    final name = [
      _text(person['name']),
      _text(person['username']),
    ].firstWhere((name) => name.isNotEmpty, orElse: () => '');
    if (name.isEmpty) return null;
    final picture = _text(person['image_url']);
    return (
      name: name,
      picture: picture.startsWith('https://') ? picture : null,
    );
  }

  static String? _playlist(Object? uri) =>
      uri is String && SpotifyLibraryClient._isPlaylist(uri)
      ? uri.split(':').last
      : null;

  /// Only a page of Spotify is passed on to others.
  static Uri? _link(Object? value) {
    final uri = Uri.tryParse(_text(value));
    return uri != null &&
            uri.isScheme('https') &&
            (uri.host == 'spotify.com' ||
                uri.host.endsWith('.spotify.com') ||
                uri.host == 'spotify.link')
        ? uri
        : null;
  }
}
