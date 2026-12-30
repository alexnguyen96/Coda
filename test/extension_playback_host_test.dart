import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/extension_playback_host.dart';
import 'package:mornye/models/extension_block.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/extension_surfaces_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';

Extension _extension(String id, {bool follows = true, bool enabled = true}) =>
    Extension(
      id: id,
      name: id,
      displayName: id,
      version: '1.0.0',
      description: '',
      enabled: enabled,
      status: 'loaded',
      capabilities: {'playbackEvents': follows},
    );

class _Extensions extends ExtensionNotifier {
  _Extensions(this._all);

  final List<Extension> _all;

  @override
  ExtensionState build() => ExtensionState(extensions: _all);

  void _show(List<Extension> extensions) =>
      state = state.copyWith(extensions: extensions);
}

class _Current extends CurrentMediaItemNotifier {
  _Current(this._items);

  final Stream<MediaItem?> _items;

  @override
  Stream<MediaItem?> build() => _items;
}

class _Controller extends MusicPlayerController {
  final did = <String>[];

  @override
  Future<void> next() async => did.add('next');

  @override
  Future<void> togglePlayPause(bool isPlaying) async =>
      did.add(isPlaying ? 'pause' : 'play');
}

class _Host {
  _Host(this.time, List<Extension> extensions, this.answer) {
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        extensionProvider.overrideWith(() => _Extensions(extensions)),
        askExtensionProvider.overrideWithValue((id, hook, arguments) {
          asked.add('$id $hook ${(arguments.single! as Map)['type']}');
          return answer(id, arguments.single! as Map);
        }),
        currentMediaItemProvider.overrideWith(() => _Current(items.stream)),
        playbackStateProvider.overrideWith((_) => states.stream),
        playQueueProvider.overrideWith((_) => const Stream.empty()),
        networkChangesProvider.overrideWithValue(network.stream),
        musicPlayerControllerProvider.overrideWithValue(controller),
      ],
    );
    container.listen(extensionPlaybackHostProvider, (_, _) {});
    time.flushMicrotasks();
  }

  final FakeAsync time;
  final Future<Object?> Function(String id, Map<Object?, Object?> event) answer;
  final asked = <String>[];
  final controller = _Controller();
  final items = StreamController<MediaItem?>.broadcast();
  final states = StreamController<PlaybackState>.broadcast();
  final network = StreamController<List<ConnectivityResult>>.broadcast();
  late final ProviderContainer container;

  void play(String name) {
    items.add(MediaItem(id: name, title: name));
    states.add(
      PlaybackState(
        playing: true,
        processingState: AudioProcessingState.ready,
        updateTime: DateTime.now(),
      ),
    );
    time.elapse(const Duration(milliseconds: 500));
  }

  void end() {
    container.dispose();
    items.close();
    states.close();
    network.close();
    time.flushMicrotasks();
    expect(time.pendingTimers, isEmpty);
  }
}

void main() {
  void run(
    List<Extension> extensions,
    Future<Object?> Function(String id, Map<Object?, Object?> event) answer,
    void Function(_Host host) body,
  ) => fakeAsync((time) {
    final host = _Host(time, extensions, answer);
    body(host);
    host.end();
  });

  test('only extensions that ask for it hear what plays', () {
    run(
      [
        _extension('a'),
        _extension('b', follows: false),
        _extension('c', enabled: false),
      ],
      (_, _) async => null,
      (host) {
        host.play('One');
        expect(host.asked, ['a playback start']);
      },
    );
  });

  test('without such an extension nothing is watched', () {
    run([_extension('b', follows: false)], (_, _) async => null, (host) {
      expect(host.states.hasListener, isFalse);
      expect(host.network.hasListener, isFalse);
      // It begins once one is turned on.
      (host.container.read(extensionProvider.notifier) as _Extensions)._show([
        _extension('b'),
      ]);
      host.time.elapse(Duration.zero);
      host.play('One');
      expect(host.asked, ['b playback start']);
    });
  });

  test('events wait for the one before, and a failure stops none', () {
    // Made while the clock is a fake one.
    late final slow = Completer<Object?>();
    run(
      [_extension('a')],
      (_, event) => event['type'] == 'start'
          ? slow.future
          : Future.error(StateError('broken')),
      (host) {
        host.play('One');
        host.play('Two');
        expect(host.asked, ['a playback start']);
        slow.complete(null);
        host.time.flushMicrotasks();
        expect(host.asked, [
          'a playback start',
          'a playback skip',
          'a playback start',
        ]);
      },
    );
  });

  test('an answer can work the player, but not without end', () {
    run(
      [_extension('a')],
      (_, event) async => {
        'player': event['type'] == 'start' ? 'next' : null,
        'refresh': ['home'],
      },
      (host) {
        host.play('0');
        expect(host.controller.did, ['next']);
        expect(
          host.container.read(
            surfaceRevisionProvider(('a', ExtensionSurface.home)),
          ),
          1,
        );
        for (var song = 1; song < 40; song++) {
          host.play('$song');
        }
        expect(host.controller.did, hasLength(20));
      },
    );
  });

  test('the network coming back is an event', () {
    run([_extension('a')], (_, _) async => null, (host) {
      host.network.add([ConnectivityResult.wifi]);
      host.network.add([ConnectivityResult.none]);
      host.network.add([ConnectivityResult.mobile]);
      host.network.add([ConnectivityResult.wifi]);
      host.time.flushMicrotasks();
      expect(host.asked, ['a playback online']);
    });
  });

  test('a song that was playing ends with the host', () {
    final said = <String>[];
    run([_extension('a')], (_, event) async {
      said.add('${event['type']} ${event['reason']}');
      return null;
    }, (host) => host.play('One'));
    expect(said, ['start play', 'end stop']);
  });
}
