import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/handover/handover_bundle.dart';
import 'package:mornye/services/handover/handover_code.dart';
import 'package:mornye/services/handover/handover_receiver.dart';
import 'package:mornye/services/handover/handover_sender.dart';
import 'package:mornye/services/link/client/link_local_network.dart';
import 'package:path/path.dart' as p;

import 'support/fake_handover.dart';

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('handover_test'));
  tearDown(() => folder.deleteSync(recursive: true));

  HandoverReceiver receiver({Duration? lifetime, List<String>? hosts}) =>
      HandoverReceiver(
        seal: FakeHandoverSeal(),
        hosts: () async => hosts ?? ['192.168.1.20'],
        directory: () async => folder,
        ensureAccess: () async {},
        lifetime: lifetime ?? const Duration(minutes: 10),
      );

  HandoverSender sender({Duration patience = Duration.zero}) => HandoverSender(
    seal: FakeHandoverSeal(),
    directory: () async => folder,
    ensureAccess: (_) async {},
    patience: patience,
  );

  /// [code] as this computer reaches it: tests have no local network.
  Uri here(HandoverCode code) => code.at('127.0.0.1');

  HandoverBundle bundle([String backup = 'the backup']) => HandoverBundle(
    accounts: {
      'keys': {'example': 'secret'},
    },
    backup: File(p.join(folder.path, 'made'))..writeAsStringSync(backup),
  );

  test('what one phone sends arrives whole at the other', () async {
    final to = receiver();
    final code = HandoverCode.parse((await to.open()).text)!;
    final seen = <double>[];
    await sender().send(code, here(code), bundle(), onProgress: seen.add);
    final got = (await to.received)!;
    expect(got.accounts, {
      'keys': {'example': 'secret'},
    });
    expect(await got.backup.readAsString(), 'the backup');
    expect(seen.last, 1);
    await got.dispose();
    // Neither end leaves a person's sign-ins behind.
    expect(folder.listSync().map((it) => p.basename(it.path)), ['made']);
  });

  test('a code takes one transfer', () async {
    final to = receiver();
    final code = await to.open();
    await sender().send(code, here(code), bundle());
    await expectLater(
      sender().send(code, here(code), bundle()),
      throwsA(_problem(HandoverProblem.notTaken)),
    );
    await (await to.received)!.dispose();
  });

  test('a file for another code is refused, and the code stays good', () async {
    final to = receiver();
    final code = await to.open();
    final other = HandoverCode(
      publicKey: Uint8List.fromList(List.filled(32, 9)),
      token: code.token,
      port: code.port,
      hosts: code.hosts,
    );
    await expectLater(
      sender().send(other, here(code), bundle()),
      throwsA(_problem(HandoverProblem.notTaken)),
    );
    expect(to.progress.value, isNull);
    await sender().send(code, here(code), bundle());
    await (await to.received)!.dispose();
  });

  test('only the path of the code answers', () async {
    final to = receiver();
    final code = await to.open();
    final client = HttpClient();
    addTearDown(client.close);
    Future<int> status(Uri uri) async {
      final response = await (await client.getUrl(uri)).close();
      await response.drain<void>();
      return response.statusCode;
    }

    expect(await status(here(code)), 200);
    expect(await status(here(code).replace(path: '/')), 404);
    expect(await status(here(code).replace(path: '/coda-move/0')), 404);
    await to.close();
    expect(await to.received, isNull);
  });

  test('a code runs out', () async {
    final to = receiver(lifetime: const Duration(milliseconds: 50));
    await to.open();
    expect(await to.received, isNull);
  });

  test('there is no code without a local network', () async {
    await expectLater(
      receiver(hosts: ['203.0.113.7']).open(),
      throwsA(isA<HandoverOfflineException>()),
    );
  });

  test('the sender tells when nothing answers', () async {
    final to = receiver(hosts: ['10.0.0.1']);
    final code = await to.open();
    await to.close();
    // Nobody is at this address, or something that is no phone of ours.
    await expectLater(
      sender().find(code),
      throwsA(_problem(HandoverProblem.notFound)),
    );
  });

  group('the code', () {
    final code = HandoverCode(
      publicKey: Uint8List.fromList(List.generate(32, (i) => i)),
      token: Uint8List.fromList(List.generate(32, (i) => 255 - i)),
      port: 40123,
      hosts: ['192.168.1.20', '10.0.0.4'],
    );

    test('comes back from its text', () {
      final again = HandoverCode.parse(code.text)!;
      expect(again.publicKey, code.publicKey);
      expect(again.token, code.token);
      expect(again.port, 40123);
      expect(again.hosts, ['192.168.1.20', '10.0.0.4']);
      expect(again.path, code.path);
    });

    test('has only what a QR code packs densely', () {
      expect(code.text, matches(RegExp(r'^[0-9A-Z $%*+\-./:]+$')));
    });

    test('keeps its token off the network', () {
      expect(code.path, isNot(contains('fffefd')));
      expect(code.path, isNot(contains('FFFEFD')));
    });

    test('leads only to the local network', () {
      for (final host in ['203.0.113.7', 'example.invalid', '', '[::1]']) {
        expect(
          HandoverCode.parse(code.text.replaceAll('10.0.0.4', host)),
          isNull,
          reason: host,
        );
      }
    });

    test('is told from others', () {
      for (final text in [
        '',
        'https://example.invalid/',
        code.text.replaceFirst('CODAMOVE1', 'CODAMOVE2'),
        code.text.replaceFirst('40123', '0'),
        code.text.replaceFirst('00', 'ZZ'),
      ]) {
        expect(HandoverCode.parse(text), isNull, reason: text);
      }
    });
  });

  test('a file that is no bundle is told', () async {
    for (final bytes in [
      <int>[],
      [0, 0, 0, 200, 1],
      [255, 255, 255, 255],
      [0, 0, 0, 2, ...utf8.encode('[]')],
    ]) {
      final file = File(p.join(folder.path, 'odd'))..writeAsBytesSync(bytes);
      await expectLater(
        HandoverBundle.read(file, folder),
        throwsFormatException,
        reason: '$bytes',
      );
    }
  });

  test('Wi-Fi comes before the network a phone shares', () async {
    InternetAddress ip(String text) => InternetAddress(text);
    final hosts = await linkLanHosts(
      interfaces: () async => [
        (name: 'rmnet0', addresses: [ip('10.9.9.9')]),
        (name: 'ap0', addresses: [ip('192.168.43.1')]),
        (name: 'wlan0', addresses: [ip('fe80::1'), ip('192.168.1.20')]),
        (name: 'tun0', addresses: [ip('10.8.0.2')]),
      ],
    );
    expect(hosts, ['192.168.1.20', '192.168.43.1']);
  });
}

Matcher _problem(HandoverProblem problem) => isA<HandoverException>().having(
  (error) => error.problem,
  'problem',
  problem,
);
