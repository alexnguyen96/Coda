import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream_request.dart';

Extension extension(
  String id, {
  bool streams = true,
  bool downloads = true,
  bool enabled = true,
  List<String> replaces = const [],
}) => Extension(
  id: id,
  name: id,
  displayName: id,
  version: '1',
  description: '',
  enabled: enabled,
  status: 'loaded',
  hasDownloadProvider: downloads,
  capabilities: {
    if (streams) 'streaming': true,
    if (replaces.isNotEmpty) 'replacesBuiltInProviders': replaces,
  },
);

const track = Track(
  id: 'one:77',
  source: 'one',
  name: 'Song',
  artistName: 'Artist',
  albumName: 'Album',
  albumArtist: 'Album artist',
  isrc: 'USAAA2400001',
  duration: 200,
  trackNumber: 3,
);

void main() {
  SongStreamRequest? request(
    Track track,
    List<Extension> extensions, {
    AppSettings settings = const AppSettings(defaultService: 'one'),
    List<String> priority = const [],
    String quality = '',
    String? provider,
    bool only = false,
    Set<String> resting = const {},
  }) => SongStreamRequest.of(
    PlayableMedia.streamedFromTrack(track),
    settings: settings,
    extensions: ExtensionState(
      extensions: extensions,
      providerPriority: priority,
    ),
    containers: const ['m4a'],
    quality: quality,
    provider: provider,
    only: only,
    resting: resting,
  );

  test('asks with the fields of a download', () {
    final asked = request(
      track,
      [extension('one'), extension('two')],
      settings: const AppSettings(
        defaultService: 'one',
        autoFallback: true,
        songLinkRegion: 'DE',
      ),
      quality: 'high',
    )!;
    expect(asked.providers, ['one', 'two']);
    expect(asked.fields, containsPair('stream_containers', ['m4a']));
    for (final MapEntry(:key, :value) in {
      'service': 'one',
      'download_provider': 'one',
      'provider_track_id': '77',
      'spotify_id': 'one:77',
      'source': 'one',
      'track_name': 'Song',
      'artist_name': 'Artist',
      'album_name': 'Album',
      'album_artist': 'Album artist',
      'isrc': 'USAAA2400001',
      'duration_ms': 200000,
      'track_number': 3,
      'quality': 'high',
      'use_extensions': true,
      'use_fallback': true,
      'songlink_region': 'DE',
      'output_dir': '',
    }.entries) {
      expect(asked.fields[key], value, reason: key);
    }
    expect(asked.fields, isNot(contains('duration_retry_exclude')));
    expect(asked.fields, isNot(contains('stream_force_refresh')));
  });

  test('only extensions that stream are asked, in the saved order', () {
    final extensions = [
      extension('one', streams: false),
      extension('two'),
      extension('three'),
      extension('off', enabled: false),
      extension('extra', downloads: false),
    ];
    expect(request(track, extensions, priority: ['three', 'two'])!.providers, [
      'three',
      'two',
      'extra',
    ]);
    // A list of allowed fallbacks names download extensions only.
    expect(
      request(
        track,
        extensions,
        settings: const AppSettings(
          defaultService: 'one',
          downloadFallbackExtensionIds: ['two'],
        ),
      )!.providers,
      ['two', 'extra'],
    );
    expect(request(track, [extension('one', streams: false)]), isNull);
  });

  test('without fallback only the selected extension is asked', () {
    const settings = AppSettings(defaultService: 'two', autoFallback: false);
    final asked = request(track, [
      extension('one'),
      extension('two'),
    ], settings: settings)!;
    expect(asked.providers, ['two']);
    expect(asked.fields['use_fallback'], false);
    // The song came from another one, which knows its id.
    expect(asked.fields['provider_track_id'], '');
    expect(asked.fields['source'], 'one');
  });

  test('a chosen extension goes first, or alone', () {
    final extensions = [extension('one'), extension('two')];
    expect(request(track, extensions, provider: 'two')!.providers, [
      'two',
      'one',
    ]);
    final only = request(track, extensions, provider: 'two', only: true)!;
    expect(only.providers, ['two']);
    expect(only.fields['use_fallback'], false);
    expect(request(track, extensions, provider: 'gone', only: true), isNotNull);
  });

  test('a resting extension is passed over while another can answer', () {
    final extensions = [extension('one'), extension('two')];
    final asked = request(track, extensions, resting: {'one'})!;
    expect(asked.service, 'two');
    expect(asked.providers, ['two']);
    expect(asked.fields['duration_retry_exclude'], ['one']);
    final all = request(track, extensions, resting: {'one', 'two'})!;
    expect(all.service, 'one');
    expect(all.fields, isNot(contains('duration_retry_exclude')));
  });

  test('a catalog id also goes in the field of its catalog', () {
    final fields = request(track, [extension('one')])!.fields;
    final field = fields.keys.firstWhere(
      (key) =>
          key.endsWith('_id') &&
          fields[key] == '' &&
          key != 'item_id' &&
          key != 'provider_track_id',
    );
    final catalog = field.substring(0, field.length - 3);
    final song = Track(
      id: '$catalog:42',
      name: 'Song',
      artistName: 'Artist',
      albumName: '',
      duration: 0,
    );
    final plain = request(song, [extension('one')])!;
    expect(plain.fields[field], '42');
    expect(plain.fields['spotify_id'], '$catalog:42');
    expect(plain.fields['source'], '');
    final stands = request(song, [
      extension('one', replaces: [catalog]),
    ])!;
    expect(stands.fields[field], '42');
    expect(stands.fields['spotify_id'], '');
    // No catalog is called by the name of another field.
    final other = request(
      const Track(
        id: 'item:42',
        name: 'Song',
        artistName: 'Artist',
        albumName: '',
        duration: 0,
      ),
      [extension('one')],
    )!;
    expect(other.fields['item_id'], '');
  });

  test('a song of this device sends no id of its own', () {
    final asked = request(
      const Track(
        id: '/storage/music/song.flac',
        source: 'local',
        name: 'Song',
        artistName: 'Artist',
        albumName: '',
        duration: 1,
      ),
      [extension('one')],
    )!;
    expect(asked.fields['spotify_id'], '');
    expect(asked.fields['provider_track_id'], '');
    expect(asked.fields['source'], '');
    expect('${asked.fields}', isNot(contains('/storage')));
  });

  test('containers follow the platform and leave playlists off a cast', () {
    expect(songStreamContainers(isIOS: true), [
      'm4a',
      'mp3',
      'flac',
      'wav',
      'hls',
      'dash',
    ]);
    expect(songStreamContainers(isIOS: false), [
      'm4a',
      'mp3',
      'flac',
      'webm',
      'ogg',
      'wav',
      'hls',
      'dash',
    ]);
    expect(
      songStreamContainers(isIOS: false, casting: true),
      allOf(isNot(contains('hls')), isNot(contains('dash'))),
    );
  });
}
