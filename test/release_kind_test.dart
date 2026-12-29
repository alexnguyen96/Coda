import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/track_provider.dart';
import 'package:mornye/utils/release_kind.dart';

void main() {
  String kind(String name, int songs, [String date = '2025-10-03']) =>
      releaseKind(type: 'album', name: name, songs: songs, date: date);

  test('a name says what a release is', () {
    expect(kind('Patient Zero - Single', 3), 'single');
    expect(kind('Lantern Song (Remixes) - Single', 5), 'single');
    expect(kind('Quiet Rooms \u2013 single', 0), 'single');
    expect(kind('The Holiday Collection - EP', 6), 'ep');
    expect(kind('Quiet Rooms EP', 7), 'ep');
    expect(kind('Quiet Rooms E.P.', 0), 'ep');
    // Words that only end alike.
    expect(kind('Single', 12), 'album');
    expect(kind('Every Single', 12), 'album');
    expect(kind('Deep', 12), 'album');
    expect(kind('Fast Asleep', 12), 'album');
  });

  test(
    'a few songs are no album, unless they are from the days of records',
    () {
      expect(kind('Lantern Song', 1), 'single');
      expect(kind('Lantern Song (Night Remix)', 3), 'single');
      expect(kind('Lantern Song', 4), 'ep');
      expect(kind('Lantern Song', 5), 'album');
      expect(kind('Two Long Sides', 2, '1973-05-25'), 'album');
      expect(kind('Lantern Song', 2, ''), 'single');
      expect(kind('Late Night (DJ Mix)', 1), 'album');
    },
  );

  test('an album of unknown length stays one', () {
    expect(kind('Lantern Song', 0), 'album');
    expect(releaseKind(type: '', name: 'Lantern Song'), 'album');
    expect(releaseKind(type: 'Album', name: 'Lantern Song'), 'album');
  });

  test('a source that knows better is believed', () {
    for (final type in ['single', 'ep', 'compilation', 'EP']) {
      expect(
        releaseKind(type: type, name: 'Lantern Song', songs: 12),
        type.toLowerCase(),
      );
    }
  });

  test('a release keeps the type its source gave', () {
    const release = ArtistAlbum(
      id: '1',
      name: 'Lantern Song - Single',
      releaseDate: '2025',
      totalTracks: 3,
      albumType: 'album',
      artists: 'Ann',
    );
    expect(release.kind, 'single');
    expect(release.albumType, 'album');
    expect(release.toJson()['albumType'], 'album');
  });
}
