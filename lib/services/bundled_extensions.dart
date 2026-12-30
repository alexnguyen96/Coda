import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('BundledExtensions');

/// The extensions that come with the app, on the systems where songs stream;
/// null elsewhere.
final bundledExtensionsProvider = Provider<BundledExtensions?>(
  (ref) => Platform.isAndroid || Platform.isIOS ? BundledExtensions() : null,
);

/// One package among the app's assets, as `scripts/package_extensions.py`
/// lists it.
typedef BundledExtension = ({
  String id,
  String name,
  String file,
  String sha256,
});

/// Installs the extensions in `assets/extensions`, so songs can stream from
/// the first start on, and brings them up to date with the app.
///
/// Each is installed once: one that the person removed stays away, and one
/// they had from elsewhere under the same name stays theirs.
class BundledExtensions {
  BundledExtensions({
    AssetBundle? assets,
    Future<Directory> Function()? temporary,
    Future<void> Function(String path)? install,
    Future<bool> Function(String path)? upgrade,
  }) : _assets = assets ?? rootBundle,
       _temporary = temporary ?? getTemporaryDirectory,
       _install = install ?? _installPackage,
       _upgrade = upgrade ?? _upgradePackage;

  static const directory = 'assets/extensions';

  /// The checksum of the package each extension was last brought to, by its
  /// id; empty for one that is the person's own.
  static const preferenceKey = 'bundled_extensions';

  final AssetBundle _assets;
  final Future<Directory> Function() _temporary;
  final Future<void> Function(String path) _install;

  /// Whether the package was newer than what is installed.
  final Future<bool> Function(String path) _upgrade;

  static Future<void> _installPackage(String path) =>
      PlatformBridge.loadExtensionFromPath(path);

  static Future<bool> _upgradePackage(String path) async {
    final check = await PlatformBridge.checkExtensionUpgrade(path);
    if (check['can_upgrade'] != true) return false;
    await PlatformBridge.upgradeExtension(path);
    return true;
  }

  /// Installs and updates what is due, given the ids that are [installed].
  /// Returns the ids that were added, in the order they are to be asked, and
  /// whether anything changed. What fails is tried again at the next start.
  Future<({List<String> added, bool changed})> sync(
    Set<String> installed,
  ) async {
    final added = <String>[];
    var changed = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final done = _read(prefs.getString(preferenceKey));
      for (final extension in await list()) {
        final (:id, name: _, :file, :sha256) = extension;
        final last = done[id];
        final here = installed.contains(id);
        // Theirs, removed by them, or as new as the app.
        if (last != null && (last.isEmpty || !here || last == sha256)) continue;
        try {
          if (last == null && here) {
            done[id] = '';
          } else {
            await _withFile(file, (path) async {
              if (here) {
                changed = await _upgrade(path) || changed;
              } else {
                await _install(path);
                added.add(id);
                changed = true;
              }
            });
            done[id] = sha256;
          }
          await prefs.setString(preferenceKey, jsonEncode(done));
        } catch (error) {
          _log.w('Could not set up the included extension $id: $error');
        }
      }
    } catch (error) {
      _log.w('Could not read the included extensions: $error');
    }
    return (added: added, changed: changed);
  }

  /// Installs [extension] because the person asked for it, after they had
  /// removed it.
  Future<void> restore(BundledExtension extension) async {
    await _withFile(extension.file, _install);
    final prefs = await SharedPreferences.getInstance();
    final done = _read(prefs.getString(preferenceKey));
    done[extension.id] = extension.sha256;
    await prefs.setString(preferenceKey, jsonEncode(done));
  }

  /// The packages that come with this version of the app.
  Future<List<BundledExtension>> list() async {
    final index = jsonDecode(
      await _assets.loadString('$directory/index.json', cache: false),
    );
    return [
      if (index case {'extensions': final List<dynamic> entries})
        for (final entry in entries)
          if (entry case {
            'id': final String id,
            'name': final String name,
            'file': final String file,
            'sha256': final String sha256,
          })
            (id: id, name: name, file: file, sha256: sha256),
    ];
  }

  /// Gives [use] the package as a file, which the backend needs.
  Future<void> _withFile(
    String name,
    Future<void> Function(String path) use,
  ) async {
    final data = await _assets.load('$directory/$name');
    final folder = await (await _temporary()).createTemp('extension');
    try {
      final file = File(p.join(folder.path, name));
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await use(file.path);
    } finally {
      await folder.delete(recursive: true).catchError((_) => folder);
    }
  }

  static Map<String, String> _read(String? saved) {
    if (saved == null) return {};
    try {
      return Map<String, String>.from(jsonDecode(saved) as Map);
    } catch (_) {
      return {};
    }
  }
}
