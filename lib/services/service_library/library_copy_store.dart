import 'dart:convert';
import 'dart:io';

import 'package:mornye/models/library_copy.dart';
import 'package:path/path.dart' as p;

/// Everything the person chose for the copies between services.
typedef LibraryCopyChoices = ({
  Map<LibraryCopyRoute, LibraryCopyChoice> routes,
  bool wifiOnly,
});

/// Keeps what is copied between services, and what has been, beside the
/// libraries themselves.
class LibraryCopyStore {
  const LibraryCopyStore(this.directory);

  final Future<Directory> Function() directory;

  Future<File> _file(String name) async =>
      File(p.join((await directory()).path, 'service_library', name));

  static String _name(LibraryCopyRoute route) =>
      'copy_${route.from.scheme}_${route.to.scheme}.json';

  static const _choices = 'copy_choices.json';

  Future<Map<String, dynamic>> _read(String name) async {
    try {
      final json = jsonDecode(await (await _file(name)).readAsString());
      if (json is Map<String, dynamic>) return json;
    } on Object {
      // None was saved, or it cannot be read. What the other library has is
      // looked at before anything is copied.
    }
    return const {};
  }

  Future<void> _write(String name, Object json) async {
    final file = await _file(name);
    await file.parent.create(recursive: true);
    final next = File('${file.path}.new');
    await next.writeAsString(jsonEncode(json), flush: true);
    await next.rename(file.path);
  }

  Future<LibraryCopyRecord> readRecord(LibraryCopyRoute route) async =>
      LibraryCopyRecord.fromJson(await _read(_name(route)));

  Future<void> writeRecord(LibraryCopyRoute route, LibraryCopyRecord record) =>
      _write(_name(route), record.toJson());

  Future<void> deleteRecord(LibraryCopyRoute route) async {
    final file = await _file(_name(route));
    if (await file.exists()) await file.delete();
  }

  Future<LibraryCopyChoices> readChoices() async {
    final json = await _read(_choices);
    final routes = json['routes'];
    return (
      routes: {
        for (final route in libraryCopyRoutes)
          route: LibraryCopyChoice.fromJson(
            routes is Map ? routes[_name(route)] : null,
          ),
      },
      wifiOnly: json['wifiOnly'] == true,
    );
  }

  Future<void> writeChoices(LibraryCopyChoices choices) => _write(_choices, {
    'routes': {
      for (final MapEntry(:key, :value) in choices.routes.entries)
        _name(key): value.toJson(),
    },
    'wifiOnly': choices.wifiOnly,
  });
}
