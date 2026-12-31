import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/services/platform_bridge.dart';

typedef AskExtension =
    Future<Object?> Function(
      String extensionId,
      String hook,
      List<Object?> arguments,
    );

/// How an extension is asked what it adds. A test answers itself.
final askExtensionProvider = Provider<AskExtension>(
  (_) => PlatformBridge.askExtensionSurface,
);

/// The extensions that are on and pass [test], in the order of the list.
List<Extension> _having(Ref ref, bool Function(Extension extension) test) {
  bool fits(Extension extension) => extension.enabled && test(extension);
  // Only another choice of extensions, or another version of one, matters.
  ref.watch(
    extensionProvider.select(
      (state) => state.extensions
          .where(fits)
          .map((extension) => '${extension.id} ${extension.version}')
          .join('\n'),
    ),
  );
  return ref.read(extensionProvider).extensions.where(fits).toList();
}

/// The extensions that add something to a place of the app.
final extensionsAddingProvider =
    Provider.family<List<Extension>, ExtensionSurface>(
      (ref, surface) => _having(ref, (extension) => extension.addsTo(surface)),
    );

/// The extensions that follow what plays.
final extensionsFollowingPlaybackProvider = Provider<List<Extension>>(
  (ref) => _having(ref, (extension) => extension.followsPlayback),
);

/// The extensions that bring the web player of a service.
final extensionsWithWebPlayersProvider = Provider<List<Extension>>(
  (ref) => _having(ref, (extension) => extension.hasWebPlayer),
);

/// A place of the app an extension is asked about. [about] is JSON with what
/// the place shows: a search, or a song.
typedef BlocksRequest = ({
  String extensionId,
  ExtensionSurface surface,
  String about,
});

/// Counts how often an extension said it has something new for a place.
class SurfaceRevision extends Notifier<int> {
  SurfaceRevision(this._place);

  // Names the place, which the family tells apart.
  // ignore: unused_field
  final (String, ExtensionSurface) _place;

  @override
  int build() => 0;

  void bump() => state++;
}

final surfaceRevisionProvider =
    NotifierProvider.family<
      SurfaceRevision,
      int,
      (String extensionId, ExtensionSurface surface)
    >(SurfaceRevision.new);

/// What Home tells the extensions: nothing.
const homeBlocksAbout = '{}';

/// Whether an extension has something to show on Home.
final extensionsOnHomeProvider = Provider.autoDispose<bool>(
  (ref) => ref
      .watch(extensionsAddingProvider(ExtensionSurface.home))
      .map(
        (extension) => ref.watch(
          extensionBlocksProvider((
            extensionId: extension.id,
            surface: ExtensionSurface.home,
            about: homeBlocksAbout,
          )).select((blocks) => blocks.value?.isNotEmpty ?? false),
        ),
      )
      // Each is watched, not only the first that has something.
      .toList()
      .contains(true),
);

/// Something an extension wants its own page to hear.
typedef ExtensionPagePost = ({String extensionId, Object? data});

/// What the open page of an extension listens to.
final extensionPagePostsProvider =
    Provider<StreamController<ExtensionPagePost>>((ref) {
      final posts = StreamController<ExtensionPagePost>.broadcast();
      ref.onDispose(posts.close);
      return posts;
    });

/// How long a search rests before the extensions hear of it.
const searchBlocksPause = Duration(milliseconds: 600);

/// How long Home keeps what an extension gave it. The extension can ask for
/// another look before.
const homeBlocksAge = Duration(hours: 1);

/// What an extension adds to a place. One that fails adds nothing.
final extensionBlocksProvider = FutureProvider.autoDispose
    .family<List<ExtensionBlock>, BlocksRequest>((ref, request) async {
      final id = request.extensionId;
      ref.watch(surfaceRevisionProvider((id, request.surface)));
      final ask = ref.watch(askExtensionProvider);
      if (request.surface == ExtensionSurface.home) {
        final age = Timer(homeBlocksAge, ref.invalidateSelf);
        ref.onDispose(age.cancel);
      }
      if (request.surface == ExtensionSurface.search) {
        await Future<void>.delayed(searchBlocksPause);
        if (!ref.mounted) return const [];
      }
      final answer = await ask(id, 'blocks', [
        request.surface.name,
        jsonDecode(request.about),
      ]);
      return parseExtensionBlocks(answer, extensionId: id);
    }, retry: (_, _) => null);
