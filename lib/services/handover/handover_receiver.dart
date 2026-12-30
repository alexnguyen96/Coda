import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_seal.dart';
import 'package:mornye/services/link/client/link_client_session.dart';
import 'package:mornye/services/link/client/link_local_network.dart';
import 'package:mornye/services/local_network_access.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _log = AppLogger('Handover');

/// The largest sealed file that is sent and taken.
const handoverMaxBytes = 128 * 1024 * 1024;

/// What the receiver answers to a look, so that a sender knows it found one.
const handoverGreeting = {'coda': 'move'};

/// The phone is on no network another phone could reach it over.
class HandoverOfflineException implements Exception {
  const HandoverOfflineException();
}

/// The phone that things move to. It waits on the local network for one file
/// sealed for its code, for as long as the code is shown.
class HandoverReceiver {
  HandoverReceiver({
    HandoverSeal seal = const ChannelHandoverSeal(),
    Future<List<String>> Function()? hosts,
    Future<Directory> Function()? directory,
    Future<void> Function()? ensureAccess,
    this.lifetime = const Duration(minutes: 10),
    this.idle = const Duration(seconds: 30),
  }) : _seal = seal,
       _hosts = hosts ?? linkLanHosts,
       _directory = directory ?? getTemporaryDirectory,
       _ensureAccess =
           ensureAccess ?? LocalNetworkAccess.instance.ensureGranted;

  final HandoverSeal _seal;
  final Future<List<String>> Function() _hosts;
  final Future<Directory> Function() _directory;
  final Future<void> Function() _ensureAccess;

  /// How long a code is good for.
  final Duration lifetime;

  /// How long a sender may send nothing.
  final Duration idle;

  final _received = Completer<HandoverBundle?>();
  final _progress = ValueNotifier<double?>(null);
  HttpServer? _server;
  Timer? _expiry;
  HandoverCode? _code;
  Uint8List? _private;
  bool _taking = false;
  bool _closed = false;

  /// How much of the file is here, null while none is on its way.
  ValueListenable<double?> get progress => _progress;

  /// What came, or null when the code ran out or [close] came first.
  Future<HandoverBundle?> get received => _received.future;

  /// Starts to wait and returns the code to show. Throws
  /// [HandoverOfflineException] without a local network and
  /// [LocalNetworkPermissionException] without the right to use it.
  Future<HandoverCode> open() async {
    await _ensureAccess();
    final hosts = [
      for (final host in await _hosts())
        if (HandoverCode.isLocalHost(host)) host,
    ].take(HandoverCode.maxHosts).toList();
    if (hosts.isEmpty) throw const HandoverOfflineException();
    final keys = await _seal.keys();
    final random = Random.secure();
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw StateError('Closed before it was open');
    }
    _server = server;
    _private = keys.private;
    final code = _code = HandoverCode(
      publicKey: keys.public,
      token: Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
      port: server.port,
      hosts: hosts,
    );
    server.idleTimeout = idle;
    server.listen(
      (request) => unawaited(_answer(request)),
      onError: (Object error) => _log.w('Waiting failed: $error'),
    );
    _expiry = Timer(lifetime, () {
      // A file on its way still gets here.
      if (!_taking) unawaited(close());
    });
    return code;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _expiry?.cancel();
    if (!_received.isCompleted) _received.complete(null);
    await _server?.close(force: true);
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    var status = HttpStatus.notFound;
    HandoverBundle? bundle;
    try {
      final from = request.connectionInfo?.remoteAddress;
      if (from != null &&
          (from.isLoopback || linkLanIpAddress(from)) &&
          request.uri.path == _code?.path) {
        if (request.method == 'GET') {
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode(handoverGreeting));
          status = HttpStatus.ok;
        } else if (request.method == 'POST') {
          (status, bundle) = await _take(request);
        }
      }
      if (status != HttpStatus.ok) response.statusCode = status;
      await response.close();
    } on Object catch (error) {
      // The other phone went away, or sent something else.
      _log.w('A transfer broke off: ${error.runtimeType}');
    }
    if (bundle == null) {
      // The code ran out while this one was on its way.
      if (_expiry?.isActive == false && !_taking) await close();
      return;
    }
    if (_closed || _received.isCompleted) {
      await bundle.dispose();
    } else {
      _received.complete(bundle);
      await close();
    }
  }

  Future<(int, HandoverBundle?)> _take(HttpRequest request) async {
    final length = request.contentLength;
    if (length <= 0) return (HttpStatus.lengthRequired, null);
    if (length > handoverMaxBytes) {
      return (HttpStatus.requestEntityTooLarge, null);
    }
    if (_taking) return (HttpStatus.conflict, null);
    _taking = true;
    Directory? folder;
    try {
      final work = folder = await (await _directory()).createTemp('handover');
      final sealed = File(p.join(work.path, 'sealed'));
      final sink = sealed.openWrite();
      var got = 0;
      try {
        await sink.addStream(
          request.timeout(idle).map((part) {
            _progress.value = (got += part.length) / length;
            return part;
          }),
        );
      } finally {
        await sink.close();
      }
      final plain = File(p.join(work.path, 'plain'));
      try {
        await _seal.open(
          private: _private!,
          token: _code!.token,
          input: sealed.path,
          output: plain.path,
        );
        final bundle = await HandoverBundle.read(plain, work);
        await plain.delete();
        await sealed.delete();
        folder = null;
        return (HttpStatus.ok, bundle);
      } on Object catch (error) {
        _log.w('What came could not be opened: ${error.runtimeType}');
        return (HttpStatus.unprocessableEntity, null);
      }
    } finally {
      await handoverClear(folder);
      _taking = false;
      // A file that arrived whole leaves the progress where it is.
      if (folder != null) _progress.value = null;
    }
  }
}
