import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_receiver.dart';
import 'package:mornye/services/handover/handover_seal.dart';
import 'package:mornye/services/local_network_access.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum HandoverProblem {
  /// No address of the code answers.
  notFound,

  /// The other phone did not take the file, or it broke off.
  notTaken,

  /// More than one transfer can hold.
  tooLarge,
}

class HandoverException implements Exception {
  const HandoverException(this.problem);

  final HandoverProblem problem;

  @override
  String toString() => 'HandoverException(${problem.name})';
}

/// The phone that things move from.
class HandoverSender {
  HandoverSender({
    HandoverSeal seal = const ChannelHandoverSeal(),
    Future<Directory> Function()? directory,
    Future<void> Function(Uri)? ensureAccess,
    this.patience = const Duration(seconds: 15),
  }) : _seal = seal,
       _directory = directory ?? getTemporaryDirectory,
       _ensureAccess = ensureAccess ?? LocalNetworkAccess.instance.ensureAccess;

  final HandoverSeal _seal;
  final Future<Directory> Function() _directory;
  final Future<void> Function(Uri) _ensureAccess;

  /// How long to look for the other phone. An iPhone asks for the local
  /// network at the first try and refuses until it has the answer.
  final Duration patience;

  static const _connect = Duration(seconds: 4);
  static const _pause = Duration(seconds: 1);

  /// How long the other phone may take to open what it got.
  static const _opens = Duration(minutes: 1);

  HttpClient _client() => HttpClient()
    ..connectionTimeout = _connect
    ..findProxy = (_) => 'DIRECT';

  /// The address of [code] that answers. Throws [HandoverException].
  Future<Uri> find(HandoverCode code) async {
    await _ensureAccess(code.at(code.hosts.first));
    final client = _client();
    final clock = Stopwatch()..start();
    try {
      while (true) {
        final found = Completer<Uri?>();
        unawaited(
          Future.wait([
            for (final host in code.hosts)
              _greets(client, code.at(host)).then((yes) {
                if (yes && !found.isCompleted) found.complete(code.at(host));
              }),
          ]).then((_) {
            if (!found.isCompleted) found.complete(null);
          }),
        );
        if (await found.future case final address?) return address;
        if (clock.elapsed + _pause >= patience) break;
        await Future<void>.delayed(_pause);
      }
    } finally {
      client.close(force: true);
    }
    throw const HandoverException(HandoverProblem.notFound);
  }

  Future<bool> _greets(HttpClient client, Uri address) async {
    try {
      final request = await client.getUrl(address).timeout(_connect);
      request.followRedirects = false;
      final response = await request.close().timeout(_connect);
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength > 1024) {
        return false;
      }
      final text = await utf8.decodeStream(response).timeout(_connect);
      final json = jsonDecode(text);
      return json is Map && json['coda'] == handoverGreeting['coda'];
    } on Object {
      return false;
    }
  }

  /// Seals [bundle] for [code] and sends it to [address], which [find] gave.
  /// Throws [HandoverException], also when [cancelled] comes first.
  Future<void> send(
    HandoverCode code,
    Uri address,
    HandoverBundle bundle, {
    void Function(double done)? onProgress,
    Future<void>? cancelled,
  }) async {
    final folder = await (await _directory()).createTemp('handover');
    try {
      final plain = File(p.join(folder.path, 'plain'));
      await bundle.write(plain);
      if (await plain.length() > handoverMaxBytes - 1024) {
        throw const HandoverException(HandoverProblem.tooLarge);
      }
      final sealed = File(p.join(folder.path, 'sealed'));
      await _seal.seal(
        public: code.publicKey,
        token: code.token,
        input: plain.path,
        output: sealed.path,
      );
      await plain.delete();
      await _post(address, sealed, onProgress, cancelled);
    } finally {
      await handoverClear(folder);
    }
  }

  Future<void> _post(
    Uri address,
    File file,
    void Function(double done)? onProgress,
    Future<void>? cancelled,
  ) async {
    final client = _client();
    unawaited(cancelled?.then((_) => client.close(force: true)));
    try {
      final length = await file.length();
      final request = await client.postUrl(address);
      request
        ..followRedirects = false
        ..contentLength = length;
      var sent = 0;
      await request.addStream(
        file.openRead().map((part) {
          onProgress?.call((sent += part.length) / length);
          return part;
        }),
      );
      final response = await request.close().timeout(_opens);
      if (response.statusCode != HttpStatus.ok) {
        throw const HandoverException(HandoverProblem.notTaken);
      }
    } on HandoverException {
      rethrow;
    } on Object {
      throw const HandoverException(HandoverProblem.notTaken);
    } finally {
      client.close(force: true);
    }
  }
}
