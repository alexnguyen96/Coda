import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:mornye/models/song_clip.dart';

/// What was found out about a song's clip: which one it is and how it runs
/// along, or that there is none.
class RememberedClip {
  const RememberedClip({
    required this.at,
    this.extensionId = '',
    this.id = '',
    this.map,
  });

  final DateTime at;
  final String extensionId;
  final String id;

  /// Null for a song without a clip.
  final SongClipMap? map;

  static RememberedClip? fromJson(Object? json) {
    if (json is! Map) return null;
    final at = json['at'];
    if (at is! int) return null;
    final map = SongClipMap.fromJson(json['map']);
    final extension = json['extension'];
    final id = json['id'];
    return RememberedClip(
      at: DateTime.fromMillisecondsSinceEpoch(at),
      extensionId: extension is String ? extension : '',
      id: id is String ? id : '',
      map: extension is String && id is String ? map : null,
    );
  }

  Map<String, Object> toJson() => {
    'at': at.millisecondsSinceEpoch,
    if (map case final map?) ...{
      'extension': extensionId,
      'id': id,
      'map': map.toJson(),
    },
  };
}

/// Lining a clip up reads the whole song, so what came of it is kept.
class SongClipMemory {
  SongClipMemory({
    Future<Directory> Function()? directory,
    DateTime Function()? now,
  }) : _directory = directory ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now;

  static const _most = 400;

  /// A clip can appear later than its song.
  static const _noneLasts = Duration(days: 3);

  final Future<Directory> Function() _directory;
  final DateTime Function() _now;

  /// In the order they were used, the last one last.
  Map<String, RememberedClip>? _clips;
  Future<void> _saving = Future.value();

  Future<File> _file() async =>
      File(p.join((await _directory()).path, 'song_clips.json'));

  Future<Map<String, RememberedClip>> _open() async {
    if (_clips case final clips?) return clips;
    final clips = <String, RememberedClip>{};
    try {
      final json = jsonDecode(await (await _file()).readAsString());
      if (json is Map) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (RememberedClip.fromJson(value) case final clip?) {
            clips['$key'] = clip;
          }
        }
      }
    } on Object {
      // None was saved yet, or it cannot be read: it is found out again.
    }
    return _clips ??= clips;
  }

  Future<RememberedClip?> find(String song) async {
    final clips = await _open();
    final clip = clips.remove(song);
    if (clip == null) return null;
    if (clip.map == null && _now().difference(clip.at) > _noneLasts) {
      return null;
    }
    return clips[song] = clip;
  }

  Future<void> keep(
    String song, {
    String extensionId = '',
    String id = '',
    SongClipMap? map,
  }) async {
    final clips = await _open();
    clips
      ..remove(song)
      ..[song] = RememberedClip(
        at: _now(),
        extensionId: extensionId,
        id: id,
        map: map,
      );
    while (clips.length > _most) {
      clips.remove(clips.keys.first);
    }
    final text = jsonEncode({
      for (final MapEntry(:key, :value) in clips.entries) key: value.toJson(),
    });
    await (_saving = _saving.then((_) => _write(text)));
  }

  Future<void> _write(String text) async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      final draft = File('${file.path}.new');
      await draft.writeAsString(text, flush: true);
      await draft.rename(file.path);
    } on FileSystemException {
      // The clip is lined up again another time.
    }
  }
}
