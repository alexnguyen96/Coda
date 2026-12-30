import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/services/podcasts/podcast_directory.dart';
import 'package:mornye/utils/artist_utils.dart';
import 'package:mornye/utils/isrc_utils.dart';
import 'package:mornye/utils/song_titles.dart';
import 'package:mornye/utils/ttl_cache.dart';

/// What somebody did for a song, in the order it is told.
enum CreditGroup { performed, written, produced, sound }

@immutable
class CreditedPerson {
  const CreditedPerson(this.name, this.roles);

  final String name;

  /// What they did beyond the name of the group, such as `bass guitar`, in
  /// the words of the database.
  final List<String> roles;
}

/// The people who made a song.
@immutable
class SongCredits {
  const SongCredits({
    this.recording,
    this.groups = const {},
    this.sources = const {},
  });

  /// The recording at MusicBrainz; null when it does not know the song.
  final String? recording;
  final Map<CreditGroup, List<CreditedPerson>> groups;

  /// Who told of them besides MusicBrainz.
  final Set<String> sources;

  /// These with what [source] says in [more]: the people missing here, and
  /// what they did where nothing is known.
  SongCredits withMore(
    String source,
    Map<CreditGroup, List<CreditedPerson>> more,
  ) {
    if (more.values.every((people) => people.isEmpty)) return this;
    String key(String name) => name.trim().toLowerCase();
    return SongCredits(
      recording: recording,
      sources: {...sources, source},
      groups: {
        for (final group in CreditGroup.values)
          if ((groups[group], more[group]) case (
            final own,
            final others,
          ) when own != null || (others?.isNotEmpty ?? false))
            group: [
              for (final person in own ?? const <CreditedPerson>[])
                person.roles.isNotEmpty
                    ? person
                    : others
                              ?.where((o) => key(o.name) == key(person.name))
                              .firstOrNull ??
                          person,
              for (final person in others ?? const <CreditedPerson>[])
                if (own?.any((o) => key(o.name) == key(person.name)) != true)
                  person,
            ],
      },
    );
  }

  bool get isEmpty => groups.isEmpty;

  /// The page anyone can add the missing people on.
  Uri? get page => recording == null
      ? null
      : Uri.https(SongCreditsFinder._host, '/recording/$recording');
}

/// What a song is looked up by.
typedef CreditedSong = ({
  String title,
  String artist,
  String isrc,

  /// Zero while it is not known.
  int seconds,

  /// Its composers by its own tags, for a song nobody else knows.
  String composer,
});

/// Finds the people who made a song at MusicBrainz, which needs no account.
class SongCreditsFinder {
  SongCreditsFinder({
    http.Client? client,
    this.pause = const Duration(milliseconds: 1100),
  }) : _client = client ?? http.Client();

  static final instance = SongCreditsFinder();

  static const _host = 'musicbrainz.org';

  /// How far two lengths of one recording can be apart, in seconds.
  static const _slack = 8;

  /// Lengths less than this many seconds apart fit equally well.
  static const _near = 4;

  /// How many recordings of a song are read for one with credits.
  static const _reads = 2;

  /// How often a question is asked while MusicBrainz is busy, which it often
  /// is for a moment.
  static const _asks = 6;

  final http.Client _client;

  /// MusicBrainz answers one question a second.
  final Duration pause;
  DateTime _free = DateTime.fromMillisecondsSinceEpoch(0);

  final _known = TtlCache<SongCredits>(
    const Duration(hours: 6),
    maxEntries: 200,
  );

  /// The credits of [song], empty when nobody has written them down. Throws
  /// a [PodcastDirectoryException] when MusicBrainz does not answer.
  Future<SongCredits> find(CreditedSong song) async {
    final isrc = normalizeIsrc(song.isrc);
    final key = [isrc, song.title, song.artist, song.composer].join('\n');
    final known = _known.get(key);
    if (known != null) return known;

    var best = const SongCredits();
    final read = <String>{};
    Future<bool> readFirst(List<_Recording> found) async {
      for (final recording in found.take(_reads)) {
        if (!read.add(recording.id)) continue;
        final credits = await _read(recording.id);
        if (best.recording == null ||
            credits.groups.length > best.groups.length) {
          best = credits;
        }
        // Writers alone are often all a second entry of the song has.
        if (best.groups.length > 1) return true;
      }
      return false;
    }

    final byCode = canonicalIsrcForCopy(isrc) == isrc && isrc.length == 12
        ? await _byIsrc(isrc, song.seconds)
        : const <_Recording>[];
    var whole = true;
    try {
      if (!await readFirst(byCode)) await readFirst(await _byName(song));
    } on PodcastDirectoryException {
      // What is there already is better than a failure.
      if (best.isEmpty) rethrow;
      whole = false;
    }
    best = _withNames(best, CreditGroup.written, song.composer);
    // The artist goes without saying at MusicBrainz.
    if (!best.isEmpty) {
      best = _withNames(best, CreditGroup.performed, song.artist);
    }
    if (whole) _known.set(key, best);
    return best;
  }

  Future<List<_Recording>> _byIsrc(String isrc, int seconds) async {
    final data = await _get('isrc/$isrc', const {});
    return _fitting(data?['recordings'], seconds, byName: false);
  }

  Future<List<_Recording>> _byName(CreditedSong song) async {
    final title = plainSongTitle(song.title);
    final artist = splitArtistNames(song.artist).firstOrNull ?? '';
    if (title.isEmpty || artist.isEmpty) return const [];
    final data = await _get('recording', {
      'query': 'recording:${_quoted(title)} AND artist:${_quoted(artist)}',
      'limit': '25',
    });
    final wanted = nameWords(title);
    return _fitting(
      [
        for (final row in _maps(data?['recordings']))
          if (nameWords(plainSongTitle('${row['title'] ?? ''}')) == wanted) row,
      ],
      song.seconds,
      byName: true,
    );
  }

  /// The recordings in [rows] that can be the song, the likeliest first.
  static List<_Recording> _fitting(
    Object? rows,
    int seconds, {
    required bool byName,
  }) {
    final found = <_Recording>[];
    for (final row in _maps(rows)) {
      final id = row['id'];
      if (id is! String || !_id.hasMatch(id) || row['video'] == true) continue;
      final length = row['length'];
      final apart = seconds > 0 && length is num
          ? (length / 1000 - seconds).abs().round()
          : null;
      // The code names the song, a name can stand for a live version.
      if (byName && apart != null && apart > _slack) continue;
      found.add((
        id: id,
        // A note tells a live version or a remix from the song itself.
        noted: '${row['disambiguation'] ?? ''}'.isNotEmpty,
        apart: apart ?? _slack,
        releases: switch (row['releases']) {
          final List<Object?> releases => releases.length,
          _ => 0,
        },
      ));
    }
    return found..sort((a, b) {
      if (a.noted != b.noted) return a.noted ? 1 : -1;
      // The one on the most releases is the one people have worked on.
      final apart = (a.apart ~/ _near).compareTo(b.apart ~/ _near);
      return apart != 0 ? apart : b.releases.compareTo(a.releases);
    });
  }

  Future<SongCredits> _read(String id) async {
    final data = await _get('recording/$id', const {
      'inc': 'artist-rels+work-rels+work-level-rels',
    });
    final people = <CreditGroup, Map<String, (String, List<String>)>>{};
    void add(Map<String, Object?> relation, _Role? Function(String) roleOf) {
      final type = relation['type'];
      final artist = relation['artist'];
      if (type is! String || artist is! Map) return;
      final role = roleOf(type);
      final credited = '${relation['target-credit'] ?? ''}'.trim();
      final name = credited.isEmpty
          ? '${artist['name'] ?? ''}'.trim()
          : credited;
      if (role == null || name.isEmpty) return;
      final attributes = [
        for (final attribute in switch (relation['attributes']) {
          final List<Object?> attributes => attributes,
          _ => const <Object?>[],
        })
          if (attribute is String) attribute,
      ];
      final (_, roles) = (people[role.group] ??= {}).putIfAbsent(
        '${artist['id'] ?? name}',
        () => (name, []),
      );
      for (final text in role.texts(type, attributes)) {
        if (!roles.contains(text)) roles.add(text);
      }
    }

    final relations = _maps(data?['relations']).toList();
    // The voices come before the instruments.
    for (final sung in const [true, false]) {
      for (final relation in relations) {
        if ((relation['type'] == 'vocal') == sung) {
          add(relation, (type) => _recordingRoles[type]);
        }
      }
    }
    for (final relation in relations) {
      final work = relation['work'];
      if (relation['type'] != 'performance' || work is! Map) continue;
      for (final written in _maps(work['relations'])) {
        add(written, (type) => _workRoles[type]);
      }
    }
    return SongCredits(
      recording: id,
      groups: {
        for (final group in CreditGroup.values)
          if (people[group] case final named?)
            group: [
              for (final (name, roles) in named.values)
                CreditedPerson(name, List.unmodifiable(roles)),
            ],
      },
    );
  }

  /// [credits] with what the song says itself where they name nobody for
  /// [missing].
  static SongCredits _withNames(
    SongCredits credits,
    CreditGroup missing,
    String text,
  ) {
    final names = splitArtistNames(text);
    if (names.isEmpty || credits.groups.containsKey(missing)) return credits;
    return SongCredits(
      recording: credits.recording,
      sources: credits.sources,
      groups: {
        for (final group in CreditGroup.values)
          group: ?(group == missing
              ? [for (final name in names) CreditedPerson(name, const [])]
              : credits.groups[group]),
      },
    );
  }

  /// The answer to [path], or null when there is no such thing.
  Future<Map<String, Object?>?> _get(
    String path,
    Map<String, String> query,
  ) async {
    final url = Uri.https(_host, '/ws/2/$path', {...query, 'fmt': 'json'});
    for (var attempt = 1; ; attempt++) {
      final now = DateTime.now();
      final start = _free.isAfter(now) ? _free : now;
      _free = start.add(pause);
      if (start.isAfter(now)) await Future<void>.delayed(start.difference(now));
      try {
        final data = await readDirectoryJson(_client, url);
        return data is Map<String, Object?> ? data : null;
      } on PodcastDirectoryException catch (error) {
        if (error.status == 404) return null;
        // It says so when many ask at once.
        if (error.status != 503 || attempt == _asks) rethrow;
      }
    }
  }

  static Iterable<Map<String, Object?>> _maps(Object? rows) =>
      rows is List ? rows.whereType<Map<String, Object?>>() : const [];

  static final _id = RegExp(r'^[0-9a-f-]{36}$');
  static final _quote = RegExp(r'(["\\])');
  static String _quoted(String text) =>
      '"${text.replaceAllMapped(_quote, (match) => '\\${match[1]}')}"';
}

typedef _Recording = ({String id, bool noted, int apart, int releases});

/// How a kind of relation is told.
class _Role {
  const _Role(this.group, [this.name = '']) : _named = false;

  /// The attributes are what they did: an instrument or a kind of voice.
  const _Role.named(this.group, this.name) : _named = true;

  final CreditGroup group;

  /// Empty where the group says it all.
  final String name;
  final bool _named;

  /// Said of how someone took part, not of what they did.
  static const _asides = {'additional', 'guest', 'solo', 'minor'};
  static final _kind = RegExp(r'\s*\([^)]*\)');

  Iterable<String> texts(String type, List<String> attributes) {
    final told = [
      for (final attribute in attributes)
        if (!_asides.contains(attribute))
          attribute.replaceAll(_kind, '').trim(),
    ];
    if (_named) return told.isEmpty ? [name] : told;
    // "co" and "executive" are kinds of a producer, "assistant" of an
    // engineer.
    final job = name.isEmpty && told.isNotEmpty ? type : name;
    if (told.contains('co')) return ['co-$job'];
    return job.isEmpty
        ? const []
        : [
            [...told, job].join(' '),
          ];
  }
}

const _recordingRoles = <String, _Role>{
  'vocal': _Role.named(CreditGroup.performed, 'vocals'),
  'instrument': _Role.named(CreditGroup.performed, 'instruments'),
  'performer': _Role(CreditGroup.performed),
  'performing orchestra': _Role(CreditGroup.performed, 'orchestra'),
  'conductor': _Role(CreditGroup.performed, 'conductor'),
  'chorus master': _Role(CreditGroup.performed, 'chorus master'),
  'concertmaster': _Role(CreditGroup.performed, 'concertmaster'),
  'producer': _Role(CreditGroup.produced),
  'remixer': _Role(CreditGroup.produced, 'remixer'),
  'mix-DJ': _Role(CreditGroup.produced, 'DJ mix'),
  'arranger': _Role(CreditGroup.produced, 'arranger'),
  'instrument arranger': _Role(CreditGroup.produced, 'arranger'),
  'vocal arranger': _Role(CreditGroup.produced, 'vocal arranger'),
  'orchestrator': _Role(CreditGroup.produced, 'orchestrator'),
  'programming': _Role(CreditGroup.produced, 'programming'),
  'engineer': _Role(CreditGroup.sound, 'engineer'),
  'audio': _Role(CreditGroup.sound, 'audio engineer'),
  'sound': _Role(CreditGroup.sound, 'sound engineer'),
  'recording': _Role(CreditGroup.sound, 'recording'),
  'mix': _Role(CreditGroup.sound, 'mixing'),
  'mastering': _Role(CreditGroup.sound, 'mastering'),
  'balance': _Role(CreditGroup.sound, 'balance engineer'),
  'editor': _Role(CreditGroup.sound, 'editor'),
  'field recordist': _Role(CreditGroup.sound, 'field recording'),
};

const _workRoles = <String, _Role>{
  'writer': _Role(CreditGroup.written),
  'composer': _Role(CreditGroup.written, 'composer'),
  'lyricist': _Role(CreditGroup.written, 'lyricist'),
  'librettist': _Role(CreditGroup.written, 'librettist'),
  'translator': _Role(CreditGroup.written, 'translator'),
  'arranger': _Role(CreditGroup.written, 'arranger'),
  'instrument arranger': _Role(CreditGroup.written, 'arranger'),
  'vocal arranger': _Role(CreditGroup.written, 'vocal arranger'),
  'orchestrator': _Role(CreditGroup.written, 'orchestrator'),
};
