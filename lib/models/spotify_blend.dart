/// Someone whose taste is in a Blend, the playlist Spotify makes from what
/// several people play.
typedef BlendMember = ({String name, String? picture});

/// What a person can do with an invitation to a Blend.
enum BlendStanding {
  /// It is their own, and nobody has joined yet.
  waiting,

  /// They can join.
  open,

  /// It has as many people as it can have.
  full,

  /// They are in it.
  joined,

  /// It does not count any more.
  ended,
}

typedef BlendInvitation = ({
  BlendStanding standing,
  String title,
  String about,
  List<BlendMember> members,

  /// The id of the playlist, once there is one.
  String? playlist,
});

/// A Blend the person is in.
typedef BlendGroup = ({
  List<BlendMember> members,

  /// Lets others join; null when nobody else can.
  Uri? link,

  /// How well the tastes match, in Spotify's words; empty when it does not
  /// say.
  String match,
});

final _blendPath = RegExp(
  r'/blend/(?:taste-match|invitation)/([0-9A-Za-z]{8,})',
);

/// The invitation in [text], the link of one. Null for another text.
String? blendInvitationIn(String text) {
  final match = _blendPath.firstMatch(text);
  final host = Uri.tryParse(text.trim())?.host;
  return host == 'open.spotify.com' ? match?.group(1) : null;
}
