import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// What goes over: a backup file and the sign-ins, which no backup file
/// holds. In a file it is the length of the sign-ins in four bytes, the
/// sign-ins as JSON and the backup.
class HandoverBundle {
  HandoverBundle({required this.accounts, required this.backup, this.folder});

  /// The sign-ins of many services take a few kilobytes.
  static const _maxAccountBytes = 4 * 1024 * 1024;

  final Map<String, dynamic> accounts;
  final File backup;

  /// Goes with the bundle when it is done with.
  final Directory? folder;

  Future<void> write(File file) async {
    final json = utf8.encode(jsonEncode(accounts));
    final sink = file.openWrite();
    try {
      sink.add((ByteData(4)..setUint32(0, json.length)).buffer.asUint8List());
      sink.add(json);
      await sink.addStream(backup.openRead());
    } finally {
      await sink.close();
    }
  }

  /// Takes [file] apart in [folder]. Throws [FormatException] for a file
  /// [write] did not make.
  static Future<HandoverBundle> read(File file, Directory folder) async {
    const broken = FormatException('Not a handover');
    final length = await file.length();
    final head = length < 4 ? null : await _bytes(file, 0, 4);
    if (head == null) throw broken;
    final size = ByteData.sublistView(head).getUint32(0);
    if (size > _maxAccountBytes || 4 + size > length) throw broken;
    final accounts = jsonDecode(utf8.decode(await _bytes(file, 4, 4 + size)));
    if (accounts is! Map<String, dynamic>) throw broken;
    final backup = File(p.join(folder.path, 'backup'));
    final sink = backup.openWrite();
    try {
      await sink.addStream(file.openRead(4 + size));
    } finally {
      await sink.close();
    }
    return HandoverBundle(accounts: accounts, backup: backup, folder: folder);
  }

  static Future<Uint8List> _bytes(File file, int from, int to) async {
    final bytes = BytesBuilder(copy: false);
    await file.openRead(from, to).forEach(bytes.add);
    return bytes.takeBytes();
  }

  Future<void> dispose() => handoverClear(folder);
}

/// Deletes a working folder. What it held was a person's sign-ins, so
/// nothing stays behind for the system to clear away later.
Future<void> handoverClear(Directory? folder) async {
  try {
    await folder?.delete(recursive: true);
  } on FileSystemException {
    // Already gone.
  }
}
