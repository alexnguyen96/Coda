import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';

List<ExtensionBlock> _parse(Object? answer) =>
    parseExtensionBlocks(answer, extensionId: 'example-a');

const _song = {
  'id': 's1',
  'name': 'One',
  'artists': 'Ann',
  'duration_ms': 61000,
};

void main() {
  test('blocks become what the app draws', () {
    final blocks = _parse([
      {
        'type': 'section',
        'title': ' Today ',
        'blocks': [
          {'type': 'text', 'text': 'Hello', 'style': 'title'},
          {'type': 'section', 'title': 'Inner', 'blocks': <Object?>[]},
        ],
      },
      {
        'type': 'card',
        'title': 'Chart',
        'image': 'https://example.invalid/a.jpg',
        'open': {'id': 'p1', 'name': 'Top', 'item_type': 'playlist'},
      },
      {
        'type': 'tracks',
        'title': 'New',
        'items': [
          _song,
          'x',
          {'id': ''},
        ],
      },
      {
        'type': 'albums',
        'items': [
          {'id': 'a1', 'name': 'Album'},
        ],
      },
      {'type': 'button', 'label': 'Go', 'icon': 'play', 'action': 'go'},
      {'type': 'image', 'image': 'https://example.invalid/b.jpg', 'ratio': 9},
    ]);
    expect(blocks, hasLength(6));
    final section = blocks[0] as SectionBlock;
    expect(section.title, 'Today');
    expect(section.blocks, hasLength(1));
    expect((section.blocks.single as TextBlock).style, BlockTextStyle.title);
    final card = blocks[1] as CardBlock;
    final opened = (card.target as OpensItem).item;
    expect(opened.isPlaylistItem, isTrue);
    expect(opened.source, 'example-a');
    final songs = blocks[2] as ItemsBlock;
    expect(songs.songs, isTrue);
    expect(songs.items.single.duration, 61);
    expect((blocks[3] as ItemsBlock).items.single.isAlbumItem, isTrue);
    expect(((blocks[4] as ButtonBlock).target as RunsAction).name, 'go');
    expect((blocks[5] as ImageBlock).ratio, 3);
  });

  test('what cannot be shown is left out', () {
    expect(_parse(null), isEmpty);
    expect(_parse('text'), isEmpty);
    expect(
      _parse([
        {'type': 'hologram'},
        {'type': 'text', 'text': '  '},
        {'type': 'card', 'title': 'Goes nowhere'},
        {'type': 'button', 'label': 'Go', 'action': 'not an action!'},
        {'type': 'image', 'image': 'http://example.invalid/a.jpg'},
        {'type': 'image', 'image': 'file:///etc/a.jpg'},
        {'type': 'tracks', 'items': <Object?>[]},
        {
          'type': 'tracks',
          'items': [
            {..._song, 'track_number': 'three'},
          ],
        },
      ]),
      isEmpty,
    );
    // One block needs no list, and there is an end to them.
    expect(_parse({'type': 'text', 'text': 'x'}), hasLength(1));
    expect(
      _parse(List.filled(30, {'type': 'text', 'text': 'x'})),
      hasLength(10),
    );
    final long = _parse({'type': 'text', 'text': '🎵' * 2000}).single;
    expect((long as TextBlock).text.runes, hasLength(1000));
  });

  test('a reply says what should happen', () {
    final reply = ExtensionReply.parse({
      'message': 'Saved',
      'refresh': ['home', 'nowhere'],
      'player': {'command': 'seek', 'position_ms': 1500},
      'play_next': [
        _song,
        {'id': 'a1', 'name': 'Album', 'item_type': 'album'},
      ],
      'post': {'n': 1},
      'open_page': true,
    }, extensionId: 'example-a');
    expect(reply.message, 'Saved');
    expect(reply.refresh, {ExtensionSurface.home});
    expect(reply.player, ExtensionPlayerCommand.seek);
    expect(reply.position, const Duration(milliseconds: 1500));
    expect(reply.playNext.single.name, 'One');
    expect(reply.post, {'n': 1});
    expect(reply.opensPage, isTrue);

    final nothing = ExtensionReply.parse({
      'player': 'seek',
      'refresh': 'menu',
    }, extensionId: 'example-a');
    expect(nothing.player, isNull);
    expect(nothing.refresh, {ExtensionSurface.menu});
    expect(ExtensionReply.parse(3, extensionId: 'a').message, isEmpty);
  });

  test('a sign-in needs a safe site and a callback of its own', () {
    WebSignIn? sign(String url, String callback) =>
        WebSignIn.parse({'url': url, 'callback': callback});
    const site = 'https://login.example.invalid/start';
    expect(sign(site, 'example://done')?.url.host, 'login.example.invalid');
    expect(sign(site, 'https://app.example.invalid/back'), isNotNull);
    for (final (url, callback) in [
      ('http://login.example.invalid', 'example://done'),
      ('javascript:alert(1)', 'example://done'),
      (site, 'javascript:alert(1)'),
      (site, 'JavaScript://x/%0aalert(1)'),
      (site, 'http://app.example.invalid/back'),
      (site, 'intent://done'),
      (site, 'done'),
      (site, ''),
    ]) {
      expect(sign(url, callback), isNull, reason: '$url $callback');
    }
  });

  test('the manifest says what an extension adds', () {
    final extension = Extension.fromJson({
      'id': 'example-a',
      'permissions': ['network:api.example.invalid', 'network:http', 'storage'],
      'capabilities': {
        'surfaces': ['home', 'player'],
        'playbackEvents': true,
        'page': 'yes',
      },
    });
    expect(extension.addsTo(ExtensionSurface.home), isTrue);
    expect(extension.addsTo(ExtensionSurface.menu), isFalse);
    expect(extension.followsPlayback, isTrue);
    expect(extension.hasPage, isFalse);
    expect(extension.networkHosts, ['api.example.invalid']);
  });
}
