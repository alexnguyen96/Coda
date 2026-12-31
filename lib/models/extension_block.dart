import 'package:mornye/models/extension.dart';
import 'package:mornye/models/track.dart';

/// The places of the app an extension can add something to. The names are
/// those of its manifest.
enum ExtensionSurface {
  /// The end of Home.
  home,

  /// Under the results of a search.
  search,

  /// The details of a song.
  song,

  /// The menu of a song, album, playlist or artist.
  menu,

  /// The menu of the song that plays.
  player,
}

/// What an extension adds to the app beside songs.
extension ExtensionAdditions on Extension {
  /// Wants to know what plays (`onPlaybackEvent`).
  bool get followsPlayback => capabilities['playbackEvents'] == true;

  /// Has a page of its own (`getPage`).
  bool get hasPage => capabilities['page'] == true;

  /// May open a website to sign in on (`onSignIn`).
  bool get signsInOnWebsites => capabilities['webSignIn'] == true;

  /// Knows how to operate the web player of its service (`getWebPlayer`).
  bool get hasWebPlayer => capabilities['webPlayer'] == true;

  /// Whether it adds something to [surface] (`getBlocks`).
  bool addsTo(ExtensionSurface surface) => switch (capabilities['surfaces']) {
    final List<dynamic> surfaces => surfaces.contains(surface.name),
    _ => false,
  };

  /// The hosts it may ask, as its manifest names them.
  List<String> get networkHosts => [
    for (final permission in permissions)
      if (permission.startsWith('network:') && permission != 'network:http')
        permission.substring('network:'.length),
  ];
}

/// What a tap on a block does.
sealed class BlockTarget {
  const BlockTarget();
}

/// Opens a page, or plays a song, of the extension.
class OpensItem extends BlockTarget {
  const OpensItem(this.item);

  final Track item;
}

/// Tells the extension, which decides.
class RunsAction extends BlockTarget {
  const RunsAction(this.name);

  final String name;
}

/// A piece of a page an extension describes and the app draws.
sealed class ExtensionBlock {
  const ExtensionBlock();
}

class SectionBlock extends ExtensionBlock {
  const SectionBlock({
    required this.title,
    required this.blocks,
    this.subtitle = '',
  });

  final String title;
  final String subtitle;
  final List<ExtensionBlock> blocks;
}

class CardBlock extends ExtensionBlock {
  const CardBlock({
    required this.title,
    required this.target,
    this.subtitle = '',
    this.image,
  });

  final String title;
  final String subtitle;
  final String? image;
  final BlockTarget target;
}

/// Songs, albums, playlists or artists.
class ItemsBlock extends ExtensionBlock {
  const ItemsBlock({required this.items, this.title = ''});

  final String title;
  final List<Track> items;

  bool get songs => !items.first.isCollection;
}

/// A button on a page, or a row of a menu.
class ButtonBlock extends ExtensionBlock {
  const ButtonBlock({
    required this.label,
    required this.icon,
    required this.target,
  });

  final String label;
  final String icon;
  final BlockTarget target;
}

enum BlockTextStyle { title, body, caption }

class TextBlock extends ExtensionBlock {
  const TextBlock(this.text, [this.style = BlockTextStyle.body]);

  final String text;
  final BlockTextStyle style;
}

class ImageBlock extends ExtensionBlock {
  const ImageBlock({required this.image, required this.ratio, this.target});

  final String image;

  /// Its width divided by its height.
  final double ratio;
  final BlockTarget? target;
}

const _mostBlocks = 10, _mostInSection = 12, _mostItems = 50;
final _action = RegExp(r'^[A-Za-z0-9_.:-]{1,64}$');

/// The blocks in the [answer] of [extensionId]: a list, or a single one. What
/// this app does not know or cannot show is left out.
List<ExtensionBlock> parseExtensionBlocks(
  Object? answer, {
  required String extensionId,
}) => _blocks(answer, extensionId, inSection: false);

List<ExtensionBlock> _blocks(
  Object? answer,
  String extensionId, {
  required bool inSection,
}) => [
  for (final block in answer is List ? answer : [answer])
    if (block is Map)
      ?_block(block.cast<String, Object?>(), extensionId, inSection: inSection),
].take(inSection ? _mostInSection : _mostBlocks).toList(growable: false);

ExtensionBlock? _block(
  Map<String, Object?> json,
  String extensionId, {
  required bool inSection,
}) {
  final title = _text(json['title'], 120);
  final target = _target(json, extensionId);
  switch (json['type']) {
    case 'section' when !inSection:
      final blocks = _blocks(json['blocks'], extensionId, inSection: true);
      return blocks.isEmpty
          ? null
          : SectionBlock(
              title: title,
              subtitle: _text(json['subtitle'], 200),
              blocks: blocks,
            );
    case 'card' when title.isNotEmpty && target != null:
      return CardBlock(
        title: title,
        subtitle: _text(json['subtitle'], 200),
        image: _picture(json['image']),
        target: target,
      );
    case 'tracks' || 'albums' || 'playlists' || 'artists':
      final kind = switch (json['type']) {
        'albums' => 'album',
        'playlists' => 'playlist',
        'artists' => 'artist',
        _ => null,
      };
      final items = json['items'];
      final parsed = [
        for (final item in items is List ? items : const <Object?>[])
          ?_item(item, extensionId, kind: kind, fixed: true),
      ].take(_mostItems).toList(growable: false);
      return parsed.isEmpty ? null : ItemsBlock(title: title, items: parsed);
    case 'button':
      final label = _text(json['label'], 40);
      return label.isEmpty || target == null
          ? null
          : ButtonBlock(
              label: label,
              icon: _text(json['icon'], 40),
              target: target,
            );
    case 'text':
      final text = _text(json['text'], 1000);
      return text.isEmpty
          ? null
          : TextBlock(
              text,
              BlockTextStyle.values.asNameMap()[json['style']] ??
                  BlockTextStyle.body,
            );
    case 'image':
      final image = _picture(json['image']), ratio = json['ratio'];
      return image == null
          ? null
          : ImageBlock(
              image: image,
              ratio: ratio is num && ratio.isFinite
                  ? ratio.toDouble().clamp(0.5, 3)
                  : 16 / 9,
              target: target,
            );
  }
  return null;
}

/// An `open` item goes before an `action`.
BlockTarget? _target(Map<String, Object?> json, String extensionId) {
  if (_item(json['open'], extensionId) case final item?) return OpensItem(item);
  final action = json['action'];
  return action is String && _action.hasMatch(action)
      ? RunsAction(action)
      : null;
}

/// A song or collection as the extension's search gives them. Of a [fixed]
/// list each is of its [kind].
Track? _item(
  Object? item,
  String extensionId, {
  String? kind,
  bool fixed = false,
}) {
  if (item is! Map) return null;
  final json = item.cast<String, dynamic>();
  // Numbers of the wrong type would throw in the parser of search results.
  for (final key in const [
    'track_number',
    'disc_number',
    'total_discs',
    'total_tracks',
  ]) {
    if (json[key] is! int?) return null;
  }
  final track = Track.fromBackendMap({
    ...json,
    'item_type': fixed ? kind : json['item_type'],
  }, source: extensionId);
  return track.id.trim().isEmpty || track.name.trim().isEmpty ? null : track;
}

String _text(Object? value, int most) {
  if (value is! String) return '';
  final text = value.trim();
  return text.length <= most
      ? text
      : String.fromCharCodes(text.runes.take(most));
}

String? _picture(Object? value) {
  if (value is! String) return null;
  final address = Uri.tryParse(value.trim());
  return address != null && address.isScheme('https') && address.host.isNotEmpty
      ? address.toString()
      : null;
}

/// What the player should do for an extension.
enum ExtensionPlayerCommand { play, pause, next, previous, seek }

/// A website to sign in on, and the address that ends the sign-in.
class WebSignIn {
  const WebSignIn({required this.url, required this.callback});

  final Uri url;
  final String callback;

  static const _closedSchemes = {
    'about',
    'blob',
    'content',
    'data',
    'file',
    'http',
    'intent',
    'javascript',
  };

  static WebSignIn? parse(Object? json) {
    if (json is! Map) return null;
    final (from, to) = (json['url'], json['callback']);
    if (from is! String || to is! String) return null;
    final url = Uri.tryParse(from.trim()), callback = Uri.tryParse(to.trim());
    if (url == null || !url.isScheme('https') || url.host.isEmpty) return null;
    if (callback == null ||
        callback.host.isEmpty ||
        _closedSchemes.contains(callback.scheme)) {
      return null;
    }
    return WebSignIn(url: url, callback: to.trim());
  }
}

/// What an extension wants to happen after a tap or an event.
class ExtensionReply {
  const ExtensionReply({
    this.message = '',
    this.refresh = const {},
    this.open,
    this.opensPage = false,
    this.player,
    this.position = Duration.zero,
    this.playNext = const [],
    this.addToQueue = const [],
    this.signIn,
    this.post,
  });

  factory ExtensionReply.parse(Object? answer, {required String extensionId}) {
    if (answer is! Map) return const ExtensionReply();
    final json = answer.cast<String, Object?>();
    List<Track> songs(Object? value) => [
      if (value is List)
        for (final item in value)
          if (_item(item, extensionId) case final song? when !song.isCollection)
            song,
    ].take(_mostItems).toList(growable: false);
    final surfaces = ExtensionSurface.values.asNameMap();
    final refresh = json['refresh'], player = json['player'];
    final command = player is Map ? player['command'] : player;
    final position = player is Map ? player['position_ms'] : null;
    final known = ExtensionPlayerCommand.values.asNameMap()[command];
    return ExtensionReply(
      message: _text(json['message'], 200),
      refresh: {
        for (final name in refresh is List ? refresh : [refresh])
          ?surfaces[name],
      },
      open: _item(json['open'], extensionId),
      opensPage: json['open_page'] == true,
      // A seek to nowhere is none.
      player: known == ExtensionPlayerCommand.seek && position is! num
          ? null
          : known,
      position: Duration(
        milliseconds: position is num && position.isFinite && position > 0
            ? position.round()
            : 0,
      ),
      playNext: songs(json['play_next']),
      addToQueue: songs(json['add_to_queue']),
      signIn: WebSignIn.parse(json['sign_in']),
      post: json['post'],
    );
  }

  /// A short note for the listener.
  final String message;

  /// The places the extension has something new for.
  final Set<ExtensionSurface> refresh;

  final Track? open;
  final bool opensPage;
  final ExtensionPlayerCommand? player;

  /// Where [ExtensionPlayerCommand.seek] goes.
  final Duration position;
  final List<Track> playNext;
  final List<Track> addToQueue;
  final WebSignIn? signIn;

  /// What the extension's own page hears, if it is open.
  final Object? post;
}
