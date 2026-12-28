import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// Makers of phones and readers whose Android devices have e-ink screens.
const _makers = [
  'mudita',
  'onyx',
  'boox',
  'bigme',
  'boyue',
  'meebook',
  'dasung',
  'minimal',
];

/// Whether an Android device by this maker and brand has an e-ink screen.
bool isPaperDevice({required String manufacturer, required String brand}) {
  final names = [manufacturer.toLowerCase(), brand.toLowerCase()];
  return _makers.any((maker) => names.any((name) => name.contains(maker)));
}

/// Whether the app runs on an e-ink device. It is false wherever that is not
/// known.
Future<bool> runsOnPaper() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    final info = await DeviceInfoPlugin().androidInfo;
    return isPaperDevice(manufacturer: info.manufacturer, brand: info.brand);
  } on Object catch (error) {
    debugPrint('Could not read the device (${error.runtimeType})');
    return false;
  }
}
