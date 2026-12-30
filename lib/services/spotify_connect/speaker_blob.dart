import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/service_library/service_client.dart';

/// Makes the sealed sign-in an older speaker takes, which only the speaker
/// with the id `speaker` and the key `speakerKey` can open.
typedef SpeakerBlobMaker =
    Future<({String blob, String key})> Function({
      required String access,
      required String device,
      required String user,
      required String speaker,
      required String speakerKey,
    });

Future<({String blob, String key})> nativeSpeakerBlob({
  required String access,
  required String device,
  required String user,
  required String speaker,
  required String speakerKey,
}) async {
  final answer = await PlatformBridge.runNativeDataJob({
    'operation': 'account_songs_speaker',
    'service': 'spotify',
    'access': access,
    'device': device,
    'user': user,
    'speaker': speaker,
    'speaker_key': speakerKey,
  });
  final blob = answer['blob'], key = answer['key'];
  if (blob is! String || key is! String) {
    throw const ServiceException(ServiceProblem.refused);
  }
  return (blob: blob, key: key);
}
