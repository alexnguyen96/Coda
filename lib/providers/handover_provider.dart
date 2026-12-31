import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/app_backup_provider.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/providers/song_meaning_provider.dart' show geniusKeyName;
import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_receiver.dart';
import 'package:mornye/services/handover/handover_sender.dart';
import 'package:mornye/services/lyrics_ai_client.dart' show LyricsAiProvider;
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path_provider/path_provider.dart';

final _log = AppLogger('HandoverAccounts');

/// Makes the end that waits, for one transfer.
final handoverReceiverProvider = Provider<HandoverReceiver Function()>(
  (_) => HandoverReceiver.new,
);

final handoverSenderProvider = Provider<HandoverSender>(
  (_) => HandoverSender(),
);

/// Where connections to other computers are kept; replaced in tests.
final handoverNetworkStorageProvider = Provider<NetworkStorageService>(
  (_) => NetworkStorageService.instance,
);

/// Where files are put together; replaced in tests.
final handoverDirectoryProvider = Provider<Future<Directory> Function()>(
  (_) => getTemporaryDirectory,
);

/// What a phone hands on is a backup without the downloads, whose files stay
/// where they are.
const handoverSelection = BackupSelection(history: false, secrets: true);

enum HandoverStage { looking, preparing, sending }

/// Sends everything there is to the phone that shows [code]. [onStage] follows
/// along, with how much is sent. Throws [HandoverException].
Future<void> handOver(
  BackupProviderReader read,
  HandoverCode code, {
  required void Function(HandoverStage stage, double? done) onStage,
  required Future<void> cancelled,
}) async {
  final sender = read(handoverSenderProvider);
  var stopped = false;
  unawaited(cancelled.then((_) => stopped = true));
  void check() {
    if (stopped) throw const HandoverException(HandoverProblem.notTaken);
  }

  onStage(HandoverStage.looking, null);
  final address = await sender.find(code);
  check();
  onStage(HandoverStage.preparing, null);
  final folder = await (await read(
    handoverDirectoryProvider,
  )()).createTemp('handover');
  try {
    try {
      await read(extensionProvider.notifier).ensureInitialized();
    } on Object catch (error) {
      _log.w('Going on without the extensions: ${error.runtimeType}');
    }
    final bundle = HandoverBundle(
      accounts: await exportHandoverAccounts(read),
      backup: await writeAppBackup(
        read,
        handoverSelection,
        outputDirectory: folder,
      ),
    );
    check();
    await sender.send(
      code,
      address,
      bundle,
      onProgress: (done) => onStage(HandoverStage.sending, done),
      cancelled: cancelled,
    );
  } finally {
    await handoverClear(folder);
  }
}

/// The sign-ins this phone hands on to another one of the same person.
///
/// Each is named here. What only counts on this phone stays: a sign-in under
/// way in a browser, the pairings with computers and speakers, and the keys
/// that lock this phone's own files.
Future<Map<String, dynamic>> exportHandoverAccounts(
  BackupProviderReader read,
) async {
  final store = read(serviceAccountStoreProvider);
  final services = <String, dynamic>{};
  for (final service in LibraryService.values) {
    if (await store.readAccount(service) case final account?
        // One without a session is signed in on a page of this phone only.
        when account.session.isNotEmpty) {
      services[service.name] = {
        'user': account.user,
        'session': account.session,
      };
    }
  }
  final runtime = read(musicPlayerRuntimeProvider);
  final keys = <String, String>{};
  for (final name in _keyNames) {
    final key = await read(lyricsAiKeyStoreProvider).read(name);
    if (key != null && key.isNotEmpty) keys[name] = key;
  }
  return {
    'services': services,
    'spotifyApp': ?await store.readSpotifyApp(),
    'lastfm': ?await runtime.lastfm.exportAccount(),
    'librefm': ?await runtime.librefm.exportAccount(),
    'listenbrainz': ?await runtime.listenBrainz.exportAccount(),
    'connections': [
      for (final it in await read(handoverNetworkStorageProvider).connections())
        it.toJson(),
    ],
    'keys': keys,
  };
}

final _keyNames = [
  for (final provider in LyricsAiProvider.values) provider.id,
  geniusKeyName,
];

/// Signs in with [accounts] from another phone. One that does not work leaves
/// the others alone; returns whether all did.
Future<bool> importHandoverAccounts(
  BackupProviderReader read,
  void Function(ProviderOrFamily provider) invalidate,
  Map<String, dynamic> accounts,
) async {
  var all = true;
  Future<void> part(String name, Future<void> Function() take) async {
    try {
      await take();
    } on Object catch (error) {
      all = false;
      _log.w('Could not take the sign-in of $name: ${error.runtimeType}');
    }
  }

  final store = read(serviceAccountStoreProvider);
  final services = _map(accounts['services']);
  for (final service in LibraryService.values) {
    if (services[service.name] case {
      'user': final String user,
      'session': final Map<String, dynamic> session,
    }) {
      await part(service.name, () async {
        // What was read as somebody else is not theirs.
        await store.deleteLibrary(service);
        await store.writeAccount(service, (user: user, session: session));
        invalidate(serviceLibraryProvider(service));
      });
    }
  }
  if (accounts['spotifyApp'] case final String app when app.isNotEmpty) {
    await part('spotifyApp', () => store.writeSpotifyApp(app));
  }

  final runtime = read(musicPlayerRuntimeProvider);
  for (final (name, take) in [
    ('lastfm', runtime.lastfm.importAccount),
    ('librefm', runtime.librefm.importAccount),
    ('listenbrainz', runtime.listenBrainz.importAccount),
  ]) {
    if (accounts[name] case final Map<String, dynamic> account) {
      await part(name, () => take(account));
    }
  }

  final storage = read(handoverNetworkStorageProvider);
  for (final json in _list(accounts['connections'])) {
    await part(
      'a connection',
      () => storage.save(NetworkConnection.fromJson(_map(json))),
    );
  }

  final keys = _map(accounts['keys']);
  for (final name in _keyNames) {
    if (keys[name] case final String key when key.isNotEmpty) {
      await part(name, () => read(lyricsAiKeyStoreProvider).write(name, key));
    }
  }
  invalidate(lyricsAiKeyProvider);
  return all;
}

/// What [accounts] signs in to, by the names people know, and how many keys
/// to other services it holds.
({List<String> names, int keys}) handoverAccountNames(
  Map<String, dynamic> accounts,
) {
  final services = _map(accounts['services']);
  return (
    names: [
      for (final service in LibraryService.values)
        if (services[service.name] is Map) service.label,
      if (accounts['lastfm'] is Map) 'Last.fm',
      if (accounts['librefm'] is Map) 'Libre.fm',
      if (accounts['listenbrainz'] is Map) 'ListenBrainz',
      for (final json in _list(accounts['connections']))
        if (_map(json)['name'] case final String name) name,
    ],
    keys: _map(accounts['keys']).length,
  );
}

Map<String, dynamic> _map(Object? json) =>
    json is Map<String, dynamic> ? json : const {};

List<Object?> _list(Object? json) => json is List ? json : const [];
