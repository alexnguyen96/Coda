import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/link/client/link_client_discovery.dart';

/// Speakers on the local network, which take a sign-in.
class FakeNeighbourhood implements LinkServiceBrowser {
  final devices = <String, Map<String, Object?>>{};

  /// What they were sent to sign in with.
  final signIns = <Map<String, String>>[];

  /// What they say to one sign-in after the other; 101 is yes, and what they
  /// say in the end.
  List<int> says = [];
  int status = 200;

  /// Called once a sign-in with something in it was taken.
  void Function()? signedIn;

  void add(String name, Map<String, Object?> about) => devices[name] = about;

  late final http.Client client = MockClient((request) async {
    final about = devices.values.first;
    if (request.url.queryParameters['action'] == 'getInfo') {
      return http.Response(jsonEncode(about), 200);
    }
    signIns.add(request.bodyFields);
    final said = says.isEmpty ? 101 : says.removeAt(0);
    if (said == 101 && request.bodyFields['blob'] != '' && status == 200) {
      signedIn?.call();
    }
    return http.Response(
      status == 200 ? jsonEncode({'status': said}) : '',
      status,
    );
  });

  @override
  Future<Stream<LinkServiceEvent>> start() async {
    // ignore: close_sinks, it is only listened to for the test.
    final events = StreamController<LinkServiceEvent>();
    for (final name in devices.keys) {
      events.add(
        LinkServiceResolved(
          name: name,
          port: 4070,
          addresses: const ['192.168.1.9'],
          attributes: const {'CPath': '/connect'},
        ),
      );
    }
    return events.stream;
  }

  @override
  Future<void> stop() async {}
}
