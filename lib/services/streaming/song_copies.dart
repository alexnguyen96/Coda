import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:mornye/services/streaming/song_stream.dart';
import 'package:mornye/services/streaming/song_stream_resolver.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _log = AppLogger('SongCopies');

/// The whole file of a song that streamed before.
@immutable
class SongCopy {
  const SongCopy({
    required this.source,
    required this.file,
    required this.size,
    required this.quality,
    required this.stream,
    this.without = const {},
  });

  final String source;
  final File file;
  final int size;

  /// The quality it was asked for in; empty for the best.
  final String quality;

  /// What it streamed as, without where from.
  final SongStream stream;

  /// The extensions that did not have the song when it streamed.
  final Set<String> without;
}

/// Songs kept as they stream, so one played again starts at once, takes no
/// data and plays offline. Only what an engine reads is kept, and only once
/// it has read the whole song. The copies played longest ago go first when
/// they take more than [maxBytes].
class SongCopies {
  SongCopies({Future<Directory> Function()? directory})
    : _directory = directory ?? _defaultDirectory;

  /// The ones of the app.
  static final instance = SongCopies();

  static const _indexName = 'index.json';

  /// The qualities extensions are asked for, the least first; any other
  /// name is an option of one extension, compared by name alone.
  static const _ranks = ['low', 'high', ''];

  final Future<Directory> Function() _directory;

  /// In the order they were played, the last one last.
  final _copies = <String, SongCopy>{};
  Future<Directory?>? _root;
  Future<void> _saving = Future.value();
  int _writers = 0;

  static Future<Directory> _defaultDirectory() async => Directory(
    p.join((await getApplicationCacheDirectory()).path, 'streamed_songs'),
  );

  /// How much the copies may take; zero keeps none.
  int get maxBytes => _maxBytes;
  int _maxBytes = 0;

  /// How many of the next songs are read whole before they play.
  int ahead = 0;

  /// Takes a new [maxBytes] and drops what no longer fits. Without one ever
  /// set, nothing is read or written.
  Future<void> resize(int bytes) async {
    if (bytes == _maxBytes) return;
    _maxBytes = bytes;
    if (await _open() == null) return;
    await _evict(keep: const {});
    _save();
  }

  /// Whether the song of [source] is here, as far as that is known without
  /// looking.
  bool holds(String source) => _copies.containsKey(source);

  /// The copy of [source] that is what [plan] would stream, or better.
  /// Without a plan, as when nothing streams, whichever copy there is.
  Future<SongCopy?> find(String source, {SongStreamPlan? plan}) async {
    if (_maxBytes <= 0 || await _open() == null) return null;
    final copy = _copies[source];
    if (copy == null || (plan != null && !_serves(copy, plan))) return null;
    // The system may clear the folder at any time.
    try {
      if (await copy.file.length() != copy.size) {
        await _drop(copy);
        return null;
      }
    } on FileSystemException {
      await _drop(copy);
      return null;
    }
    if (!identical(_copies[source], copy)) return _copies[source];
    _copies
      ..remove(source)
      ..[source] = copy;
    _save();
    return copy;
  }

  static bool _serves(SongCopy copy, SongStreamPlan plan) {
    // An extension asked before the copy's that may have the song: one that
    // is new, moved up, or only failed that time.
    if (plan.providers.where((id) => !copy.without.contains(id)).firstOrNull !=
        copy.stream.provider) {
      return false;
    }
    if (copy.quality == plan.quality) return true;
    final (kept, asked) = (
      _ranks.indexOf(copy.quality),
      _ranks.indexOf(plan.quality),
    );
    return asked >= 0 && kept > asked;
  }

  /// Starts keeping the song of [source] as [stream] is read; null when it
  /// is not kept, such as one that comes in parts.
  SongCopyWriter? write(String source, SongStream stream, String quality) =>
      _maxBytes <= 0 || stream.isHls || stream.playsOnly
      ? null
      : SongCopyWriter._(this, source, stream, quality, ++_writers);

  /// Forgets the copy of [source], as when it does not play.
  Future<void> remove(String source) async {
    if (_copies[source] case final copy?) await _drop(copy);
  }

  /// Waits for what is still being saved.
  @visibleForTesting
  Future<void> flush() => _saving;

  Future<Directory?> _open() => _root ??= _load();

  /// Reads what earlier runs kept. Files the index does not name, such as
  /// a song that stopped half way, are deleted.
  Future<Directory?> _load() async {
    try {
      final root = await _directory();
      await root.create(recursive: true);
      final named = <String>{};
      try {
        final index = File(p.join(root.path, _indexName));
        for (final row in jsonDecode(await index.readAsString()) as List) {
          final copy = _copyFrom(row as Map<dynamic, dynamic>, root);
          if (copy == null) continue;
          _copies[copy.source] = copy;
          named.add(p.basename(copy.file.path));
        }
      } on PathNotFoundException {
        // Nothing kept yet.
      } catch (error) {
        _log.w('The list of streamed songs was unreadable: $error');
        _copies.clear();
        named.clear();
      }
      await for (final entity in root.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name != _indexName && !named.contains(name)) {
          await _delete(entity);
        }
      }
      return root;
    } catch (error) {
      _log.w('Streamed songs are not kept: $error');
      return null;
    }
  }

  static SongCopy? _copyFrom(Map<dynamic, dynamic> row, Directory root) {
    final name = row['file'];
    final size = row['size'];
    final source = row['source'];
    if (name is! String ||
        p.basename(name) != name ||
        size is! int ||
        source is! String) {
      return null;
    }
    final file = File(p.join(root.path, name));
    int? number(String key) =>
        row[key] is int && row[key] as int > 0 ? row[key] as int : null;
    String? text(String key) => row[key] is String ? row[key] as String : null;
    final milliseconds = number('duration');
    return SongCopy(
      source: source,
      file: file,
      size: size,
      quality: text('asked') ?? '',
      stream: SongStream(
        url: file.uri,
        mimeType: text('mime'),
        container: text('container'),
        codec: text('codec'),
        bitrate: number('bitrate'),
        sampleRate: number('sample_rate'),
        bitDepth: number('bit_depth'),
        duration: milliseconds == null
            ? null
            : Duration(milliseconds: milliseconds),
        provider: text('provider') ?? '',
        providerName: text('provider_name') ?? '',
        trackId: text('track') ?? '',
        quality: text('quality') ?? '',
        qualityLabel: text('label'),
      ),
      without: {
        if (row['without'] case final List<dynamic> ids)
          ...ids.whereType<String>(),
      },
    );
  }

  /// Neither the address nor its headers, which can hold an account's keys.
  static Map<String, Object> _rowOf(SongCopy copy) => {
    'source': copy.source,
    'file': p.basename(copy.file.path),
    'size': copy.size,
    'asked': copy.quality,
    'mime': ?copy.stream.mimeType,
    'container': ?copy.stream.container,
    'codec': ?copy.stream.codec,
    'bitrate': ?copy.stream.bitrate,
    'sample_rate': ?copy.stream.sampleRate,
    'bit_depth': ?copy.stream.bitDepth,
    'duration': ?copy.stream.duration?.inMilliseconds,
    'provider': copy.stream.provider,
    'provider_name': copy.stream.providerName,
    'track': copy.stream.trackId,
    'quality': copy.stream.quality,
    'label': ?copy.stream.qualityLabel,
    if (copy.without.isNotEmpty) 'without': [...copy.without],
  };

  void _save() {
    final text = jsonEncode([for (final copy in _copies.values) _rowOf(copy)]);
    _saving = _saving.then((_) async {
      try {
        final root = await _open();
        if (root == null) return;
        await root.create(recursive: true);
        final path = p.join(root.path, _indexName);
        final draft = File('$path.new');
        await draft.writeAsString(text, flush: true);
        await draft.rename(path);
      } catch (error) {
        _log.w('The list of streamed songs was not saved: $error');
      }
    });
  }

  Future<void> _drop(SongCopy copy) async {
    if (identical(_copies[copy.source], copy)) _copies.remove(copy.source);
    _save();
    await _delete(copy.file);
  }

  Future<void> _evict({required Set<String> keep}) async {
    var bytes = _copies.values.fold(0, (sum, copy) => sum + copy.size);
    for (final copy in _copies.values.toList()) {
      if (bytes <= _maxBytes) return;
      if (keep.contains(copy.source)) continue;
      _copies.remove(copy.source);
      bytes -= copy.size;
      await _delete(copy.file);
    }
  }

  Future<SongCopy> _add(SongCopy copy) async {
    final previous = _copies.remove(copy.source);
    _copies[copy.source] = copy;
    if (previous != null && previous.file.path != copy.file.path) {
      await _delete(previous.file);
    }
    // The song playing and the one before it are never the first to go.
    final latest = _copies.keys.toList().reversed.take(2).toSet();
    await _evict(keep: latest);
    _save();
    return copy;
  }

  static Future<void> _delete(FileSystemEntity entity) async {
    try {
      await entity.delete(recursive: entity is Directory);
    } on FileSystemException {
      // Gone already.
    }
  }
}

/// Puts one song together from the parts an engine reads, in any order.
class SongCopyWriter {
  SongCopyWriter._(
    this._copies,
    this._source,
    this._stream,
    this._quality,
    this._number,
  );

  final SongCopies _copies;
  final String _source;
  final SongStream _stream;
  final String _quality;
  final int _number;

  /// The parts written, in order and apart from each other.
  final _parts = <({int start, int end})>[];
  Future<void> _work = Future.value();
  RandomAccessFile? _file;
  File? _draft;
  bool _ended = false;
  bool _closed = false;

  /// The finished copy, once the whole song was read.
  SongCopy? copy;

  /// Whether it takes nothing more: the song is whole, or not kept.
  bool get ended => _ended || _closed;

  /// How many bytes from [at] on it has already.
  int held(int at) {
    if (ended && copy == null) return 0;
    for (final part in _parts) {
      if (part.start <= at && part.end > at) return part.end - at;
    }
    return 0;
  }

  /// The [count] bytes from [at] on, which it said it [held]; null when they
  /// are gone since.
  Future<List<int>?> read(int at, int count) {
    final answer = Completer<List<int>?>();
    _work = _work.then((_) async {
      List<int>? bytes;
      try {
        bytes = await _read(at, count);
      } on FileSystemException {
        // The system cleared the folder.
      }
      answer.complete(bytes == null || bytes.isEmpty ? null : bytes);
    });
    return answer.future;
  }

  Future<List<int>?> _read(int at, int count) async {
    if (copy case final copy?) {
      final file = await copy.file.open();
      try {
        await file.setPosition(at);
        return await file.read(count);
      } finally {
        await file.close();
      }
    }
    final file = _file;
    if (file == null || held(at) < count) return null;
    await file.setPosition(at);
    return file.read(count);
  }

  /// Takes the [bytes] of the song from [at] on. [total] is its length; a
  /// song of unknown length is not kept.
  Future<void> add(int at, List<int> bytes, int? total) {
    if (_closed || _ended || bytes.isEmpty || total == null) {
      return Future.value();
    }
    if (total > _copies.maxBytes ~/ 2) return close();
    if (_covers(at, at + bytes.length)) return Future.value();
    return _work = _work.then((_) => _add(at, bytes, total));
  }

  Future<void> _add(int at, List<int> bytes, int total) async {
    if (_ended) return;
    try {
      final file = _file ??= await _start();
      if (file == null) return await _end();
      await file.setPosition(at);
      await file.writeFrom(bytes);
      _join(at, at + bytes.length);
      if (_covers(0, total)) await _finish(total);
    } catch (error) {
      // Such as a full disk; the song plays on without a copy.
      _log.w('A streamed song was not kept: $error');
      await _end();
    }
  }

  Future<RandomAccessFile?> _start() async {
    final root = await _copies._open();
    if (root == null) return null;
    await root.create(recursive: true);
    final name = sha256.convert(utf8.encode('$_source\n$_quality'));
    final draft = _draft = File(p.join(root.path, '$name.$_number.part'));
    return draft.open(mode: FileMode.write);
  }

  bool _covers(int start, int end) =>
      _parts.any((part) => part.start <= start && part.end >= end);

  void _join(int start, int end) {
    var joined = (start: start, end: end);
    _parts.removeWhere((part) {
      if (part.end < joined.start || part.start > joined.end) return false;
      joined = (
        start: part.start < joined.start ? part.start : joined.start,
        end: part.end > joined.end ? part.end : joined.end,
      );
      return true;
    });
    _parts.add(joined);
  }

  Future<void> _finish(int total) async {
    _ended = true;
    final (draft, file) = (_draft!, _file!);
    _file = null;
    await file.close();
    if (await draft.length() != total) {
      return SongCopies._delete(draft);
    }
    final name = p.basenameWithoutExtension(draft.path);
    final whole = await draft.rename(
      p.join(draft.parent.path, '$name.${_stream.container ?? 'audio'}'),
    );
    copy = await _copies._add(
      SongCopy(
        source: _source,
        file: whole,
        size: total,
        quality: _quality,
        stream: _stream,
        without: {
          for (final attempt in _stream.attempts)
            if (attempt.failure == SongStreamFailure.notFound) attempt.provider,
        },
      ),
    );
  }

  Future<void> _end() async {
    _ended = true;
    final (draft, file) = (_draft, _file);
    _file = null;
    try {
      await file?.close();
    } on FileSystemException {
      // Nothing more to write to it.
    }
    if (draft != null) await SongCopies._delete(draft);
  }

  /// Nothing more of the song comes. What is not whole is deleted.
  Future<void> close() {
    if (_closed) return _work;
    _closed = true;
    return _work = _work.then((_) => _ended ? null : _end());
  }
}
