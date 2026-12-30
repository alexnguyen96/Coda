import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart'
    show ConnectivityResult;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/controllers/extension_surface_actions.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/services/app_navigation_service.dart';
import 'package:mornye/services/connectivity_monitor.dart';
import 'package:mornye/services/extension_playback_events.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:material_ui/material_ui.dart' show Text;

final _log = AppLogger('ExtensionPlayback');

/// Whether the network comes and goes. A test gives its own.
final networkChangesProvider = Provider<Stream<List<ConnectivityResult>>>(
  (_) => ConnectivityMonitor.instance.changes,
);

/// Tells the extensions that follow playback what plays, for as long as one
/// of them is on. Nothing is watched without one.
final extensionPlaybackHostProvider = Provider<void>((ref) {
  final following = ref.watch(extensionsFollowingPlaybackProvider);
  if (following.isEmpty) return;
  final ask = ref.watch(askExtensionProvider);
  final mailboxes = [
    for (final extension in following) _Mailbox(ref, ask, extension),
  ];
  final events = ExtensionPlaybackEvents(
    send: (event) {
      for (final mailbox in mailboxes) {
        mailbox.add(event);
      }
    },
  );
  ref.onDispose(events.dispose);

  void update() {
    final item = ref.read(currentMediaItemProvider).value;
    final state = ref.read(playbackStateProvider).value;
    if (state != null) events.update(item, state);
  }

  void queue() {
    final items = ref.read(playQueueProvider).value ?? const [];
    final index = ref.read(currentQueueIndexProvider);
    events.queue(index < 0 ? const [] : items.skip(index + 1));
  }

  ref
    ..listen(currentMediaItemProvider, (_, _) => update())
    ..listen(playbackStateProvider, (_, _) => update())
    ..listen(playQueueProvider, (_, _) => queue())
    ..listen(currentQueueIndexProvider, (_, _) => queue());
  update();

  bool? online;
  final network = ref.watch(networkChangesProvider).listen((results) {
    final now = results.any((result) => result != ConnectivityResult.none);
    if (now && online == false) events.online();
    online = now;
  }, onError: (Object _) {});
  ref.onDispose(network.cancel);
});

/// The events one extension has yet to hear, in order.
class _Mailbox {
  _Mailbox(this._ref, this._ask, this._extension);

  final Ref _ref;

  /// Still works for the last event, which the end of the host causes.
  final AskExtension _ask;
  final Extension _extension;
  final _waiting = <Map<String, Object?>>[];
  bool _busy = false;

  /// A stuck extension hears of the latest only.
  static const _most = 40;

  /// How often in a minute an extension may work the player by itself.
  static const _mostCommands = 20;
  final _commands = <DateTime>[];

  void add(Map<String, Object?> event) {
    _waiting.add(event);
    if (_waiting.length > _most) {
      final progress = _waiting.indexWhere((it) => it['type'] == 'progress');
      _waiting.removeAt(progress < 0 ? 0 : progress);
    }
    if (!_busy) unawaited(_deliver());
  }

  Future<void> _deliver() async {
    _busy = true;
    try {
      while (_waiting.isNotEmpty) {
        final event = _waiting.removeAt(0);
        try {
          final answer = await _ask(_extension.id, 'playback', [event]);
          if (!_ref.mounted) return;
          await _apply(
            ExtensionReply.parse(answer, extensionId: _extension.id),
          );
        } catch (error) {
          _log.w('${_extension.id} failed on ${event['type']}: $error');
        }
        if (!_ref.mounted) return;
      }
    } finally {
      _busy = false;
    }
  }

  /// An event can lead to a note, a fresh block or a command to the player.
  /// Pages only open when the listener asks.
  Future<void> _apply(ExtensionReply reply) async {
    for (final surface in reply.refresh) {
      _ref
          .read(surfaceRevisionProvider((_extension.id, surface)).notifier)
          .bump();
    }
    if (reply.post case final data?) {
      _ref.read(extensionPagePostsProvider).add((
        extensionId: _extension.id,
        data: data,
      ));
    }
    if (reply.message.isNotEmpty) {
      final context = AppNavigationService.rootNavigatorKey.currentContext;
      if (context != null && context.mounted) {
        showAppSnackBar(
          context,
          content: Text('${_extension.displayName}: ${reply.message}'),
        );
      }
    }
    if (reply.player == null) return;
    final now = DateTime.now();
    _commands.removeWhere(
      (at) => now.difference(at) > const Duration(minutes: 1),
    );
    if (_commands.length >= _mostCommands) return;
    _commands.add(now);
    await runExtensionPlayerCommand(
      _ref.read(musicPlayerControllerProvider),
      reply,
      playing: _ref.read(playbackPlayingProvider),
    );
  }
}
