import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/library_copy.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/service_library/library_copier.dart';
import 'package:mornye/services/service_library/service_client.dart';
import 'package:mornye/services/service_library/service_writer.dart';
import 'package:mornye/services/service_library/spotify_client.dart';

import 'support/fake_music_service.dart';

const _toApple = (from: LibraryService.spotify, to: LibraryService.appleMusic);

void main() {
  late FakeMusicService spotify;
  late FakeMusicService apple;
  late Map<LibraryService, LibraryCopyRecord> records;
  late DateTime now;

  /// Ends the copy once this was asked for.
  String? stopsAt;
  final progress = <LibraryCopyProgress>[];

  final names = ['One', 'Two', 'Three', 'Four', 'Five'];
  final [one, two, three, four, five] = names.map(worldSong).toList();

  setUp(() {
    spotify = FakeMusicService(LibraryService.spotify)
      ..sells([one, two, three, four, five]);
    apple = FakeMusicService(LibraryService.appleMusic)
      ..sells([one, two, three, four, five]);
    records = {
      for (final service in LibraryService.values) service: LibraryCopyRecord(),
    };
    now = DateTime(2026, 12, 1);
    stopsAt = null;
    progress.clear();
  });

  Future<void> copy({
    bool back = false,
    Set<LibraryCopyKind> kinds = const {LibraryCopyKind.playlists},
    Set<String>? playlists,
    Map<String, String> links = const {},
  }) {
    final route = back
        ? (from: _toApple.to, to: _toApple.from)
        : (from: _toApple.from, to: _toApple.to);
    final (from, to) = back ? (apple, spotify) : (spotify, apple);
    // Everything goes through the file, as between two starts of the app.
    LibraryCopyRecord kept(LibraryService service) =>
        records[service] = LibraryCopyRecord.fromJson(
          jsonDecode(jsonEncode(records[service]!.toJson()))
              as Map<String, dynamic>,
        );
    return LibraryCopier(
      route: route,
      from: from,
      to: to,
      source: from.library,
      target: to.library,
      choice: LibraryCopyChoice(kinds: kinds, playlists: playlists),
      record: kept(route.from),
      back: kept(route.to),
      links: links,
      save: () async {},
      stopped: () => apple.log.any((line) => line.startsWith(stopsAt ?? '-')),
      onProgress: progress.add,
      now: () => now,
    ).run();
  }

  LibraryCopyRecord record() => records[LibraryService.spotify]!;
  Iterable<String> marked(FakeMusicService service) =>
      service.marked.map((song) => song.name);

  group('favorites', () {
    const kinds = {LibraryCopyKind.favorites};

    test('come in the order they were marked, without those there', () async {
      spotify.marked.addAll([three, two, one].map(spotify.own));
      apple.marked.add(apple.own(two));
      await copy(kinds: kinds);
      expect(marked(apple), ['Three', 'One', 'Two']);
      expect(record().copied, 2);

      apple.log.clear();
      apple.looked.clear();
      await copy(kinds: kinds);
      expect(apple.log, isEmpty);
      expect(apple.looked, isEmpty);
    });

    test('taken out over there stay out, new ones come', () async {
      spotify.marked.add(spotify.own(one));
      await copy(kinds: kinds);
      apple.marked.clear();
      spotify.marked.insert(0, spotify.own(two));
      await copy(kinds: kinds);
      expect(marked(apple), ['Two']);
    });

    test('that are missing are named, and looked for after a month', () async {
      apple.songs.remove('Two');
      spotify.marked.addAll([two, one].map(spotify.own));
      await copy(kinds: kinds);
      expect(marked(apple), ['One']);
      expect(record().missing.values.single.name, 'Two');
      expect(record().missing.values.single.artist, 'Ann');

      apple.looked.clear();
      await copy(kinds: kinds);
      expect(apple.looked, isEmpty);
      now = now.add(const Duration(days: 31));
      apple.sells([two]);
      await copy(kinds: kinds);
      expect(marked(apple), ['Two', 'One']);
      expect(record().missing, isEmpty);
    });

    test('do not come back from where they were copied to', () async {
      // The other service has it as another recording.
      apple.songs['One'] = worldSong(
        'One',
        length: 140,
        code: false,
      ).copyWith(id: 'apple-music:One');
      spotify.marked.add(spotify.own(one));
      await copy(kinds: kinds);
      await copy(back: true, kinds: kinds);
      expect(spotify.log, isEmpty);
    });

    test('a concert is not the song', () async {
      final live = worldSong('One - Live', length: 180, code: false);
      apple.sells([live]);
      apple.marked.add(apple.own(one.copyWith(isrc: '')));
      spotify.marked.add(spotify.own(live));
      await copy(kinds: kinds);
      expect(marked(apple), ['One - Live', 'One']);
    });
  });

  group('a playlist', () {
    test('is made with its songs, and only new ones follow', () async {
      spotify.list('p', [one, two], name: 'Mix');
      await copy();
      expect(apple.log, ['make Mix', 'add One Two']);
      expect(progress.last.playlist, 'Mix');

      apple.log.clear();
      spotify.list('p', [three, one, two], name: 'Mix');
      apple.lists['made-0']!.songs.removeWhere((song) => song.name == 'One');
      await copy();
      expect(apple.log, ['add Three']);
      expect(apple.namesIn('made-0'), ['Two', 'Three']);
    });

    test('that has not changed is not read again', () async {
      spotify.list('p', [one], revision: 'a');
      await copy();
      final reads = spotify.reads + apple.reads;
      await copy();
      expect(spotify.reads + apple.reads, reads);
    });

    test('that both have is not made twice', () async {
      spotify.list('p', [one, two, three], name: 'Mix');
      apple.list('q', [three, one], name: 'Mix');
      await copy(links: {'p': 'q'});
      expect(apple.log, ['add Two']);
      expect(apple.lists, hasLength(1));
    });

    test("of someone else's that both have is left alone", () async {
      spotify.list('p', [one, two], editable: false);
      apple.list('q', [one], editable: false);
      await copy(links: {'p': 'q'});
      expect(apple.log, isEmpty);
    });

    test('that was deleted over there stays away until chosen again', () async {
      spotify.list('p', [one]);
      await copy();
      apple.lists.clear();
      spotify.list('p', [one, two]);
      now = now.add(const Duration(days: 1));
      await copy();
      expect(apple.lists, isEmpty);
      record().forgetPlaylist('p');
      await copy();
      expect(apple.namesIn('made-0'), ['One', 'Two']);
    });

    test('goes on where a lost answer left it', () async {
      spotify.list('p', [one, two]);
      apple.loses = 'make';
      await expectLater(copy(), throwsA(isA<LibraryCopyFailure>()));
      apple.loses = 'add';
      await expectLater(copy(), throwsA(isA<LibraryCopyFailure>()));
      await copy();
      expect(apple.lists, hasLength(1));
      expect(apple.namesIn('made-0'), ['One', 'Two']);
    });

    test('keeps both in step when it is copied both ways', () async {
      spotify.list('p', [one], name: 'Mix');
      await copy();
      apple.lists['made-0']!.songs.add(apple.own(two));
      await copy(back: true);
      expect(spotify.namesIn('p'), ['One', 'Two']);
      expect(spotify.lists, hasLength(1));
      await copy();
      expect(apple.namesIn('made-0'), ['One', 'Two']);
    });

    test('only comes when it is chosen, and songs with hearts are none', () {
      spotify
        ..list('p', [one])
        ..list('q', [two])
        ..list(SpotifyClient.likedId, [three]);
      return copy(playlists: {'q', SpotifyClient.likedId}).then((_) {
        expect(apple.log, ['make q', 'add Two']);
      });
    });

    test('that fails does not hold up the others', () async {
      spotify
        ..list('a', [one])
        ..list('b', [two])
        ..failing['read b'] = 1;
      await expectLater(
        copy(),
        throwsA(
          isA<LibraryCopyFailure>().having(
            (failure) => failure.service,
            'service',
            LibraryService.spotify,
          ),
        ),
      );
      expect(apple.log, ['make a', 'add One']);
      await copy();
      expect(apple.log.last, 'add Two');
    });

    test('a busy service ends the copy at once', () async {
      spotify
        ..list('a', [one])
        ..list('b', [two])
        ..failing['read b'] = 1
        ..problem = ServiceProblem.busy;
      await expectLater(copy(), throwsA(isA<LibraryCopyFailure>()));
      expect(apple.log, isEmpty);
    });
  });

  test('a song has one name at each service', () {
    expect(LibraryService.appleMusic.songId('1'), 'apple-music:1');
    expect(LibraryService.spotify.songId('spotify:track:1'), 'spotify:track:1');
    // The extension of the service plays it by the same.
    expect(LibraryService.youtubeMusic.songId('a-1'), 'a-1');
  });

  test('a stopped copy keeps what it has done', () async {
    final many = [for (var i = 0; i < 60; i++) worldSong('Song $i')];
    spotify
      ..sells(many)
      ..list('p', many);
    apple.sells(many);
    stopsAt = 'add';
    await expectLater(copy(), throwsA(isA<LibraryCopyStopped>()));
    expect(apple.namesIn('made-0'), hasLength(25));
    stopsAt = null;
    await copy();
    expect(apple.namesIn('made-0'), [for (final song in many) song.name]);
  });

  test('albums come without those there and those of a song or two', () async {
    ServiceAlbum album(String name, List<Track> songs) => ServiceAlbum(
      id: 'spotify:album:$name',
      name: name,
      artist: 'Ann',
      tracks: songs,
    );
    AlbumOffer offer(String name, int count) =>
        (id: name, name: name, artist: 'Ann', count: count);
    spotify.kept.addAll([
      album('New', [one, two]),
      album('Here', [three]),
      album('Part', [four]),
      album('Unknown', [five]),
      album('Old', [one]),
    ]);
    apple
      ..kept.add(
        ServiceAlbum(
          id: 'apple-music:album:l.1',
          name: 'Here - Single',
          artist: 'Ann & Bob',
          tracks: [three],
        ),
      )
      ..catalog.addAll({
        'New': offer('New', 2),
        'Part': offer('Part', 12),
        'Old': offer('Old', 1),
      });
    await copy(kinds: {LibraryCopyKind.albums});
    expect(apple.log, ['albums Old New']);
    expect(record().missing.values.single.name, 'Unknown');
    apple.looked.clear();
    await copy(kinds: {LibraryCopyKind.albums});
    expect(apple.looked, isEmpty);
  });

  test('artists are found by a song of theirs', () async {
    const ann = ServiceArtist(id: 'spotify:artist:1', name: 'Ann');
    const bob = ServiceArtist(id: 'spotify:artist:2', name: 'Bob');
    const cat = ServiceArtist(id: 'spotify:artist:3', name: 'Cat');
    spotify
      ..followed.addAll([ann, bob, cat])
      ..kept.add(
        ServiceAlbum(
          id: 'spotify:album:1',
          name: 'Blue',
          artist: 'Ann',
          tracks: [worldSong('Duet', artist: 'Ann, Bob')],
        ),
      );
    apple
      ..followed.add(const ServiceArtist(id: 'x', name: 'ANN'))
      ..people.addAll({'Ann', 'Bob'});
    await copy(kinds: {LibraryCopyKind.artists});
    expect(apple.log, ['artists Bob/Duet']);
    expect(record().missing.values.single.name, 'Cat');
  });

  test('the closest song is the one as long', () {
    SongOffer offer(String id, String name, int seconds) =>
        (id: id, name: name, artists: ['Ann'], seconds: seconds);
    const song = Track(
      id: 'x',
      name: 'Blue',
      artistName: 'Ann',
      albumName: '',
      duration: 200,
    );
    expect(
      closestSong(song, [
        offer('live', 'Blue (Live)', 260),
        offer('edit', 'Blue', 170),
        offer('right', 'Blue', 201),
      ]),
      'right',
    );
    expect(closestSong(song, [offer('live', 'Blue - Live', 260)]), isNull);
    expect(
      closestSong(song, [offer('new', 'Blue - Remastered 2011', 203)]),
      'new',
    );
  });

  test('the closest album is the edition with as many songs', () {
    const album = ServiceAlbum(id: 'x', name: 'Blue', artist: 'Ann', count: 12);
    AlbumOffer offer(String id, int count, [String artist = 'Ann']) =>
        (id: id, name: 'Blue', artist: artist, count: count);
    expect(
      closestAlbum(album, [
        offer('deluxe', 20),
        offer('other', 12, 'Bob'),
        offer('right', 11),
      ])?.id,
      'right',
    );
    expect(closestAlbum(album, [offer('other', 12, 'Bob')]), isNull);
  });
}
