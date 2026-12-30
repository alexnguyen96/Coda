import 'package:mornye/models/extension.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/download_metadata_resolver.dart';
import 'package:mornye/services/download_request_payload.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/utils/int_utils.dart';
import 'package:mornye/utils/stream_source.dart';

/// The containers a stream may come in, best first: what the platform's
/// players open without a conversion.
List<String> songStreamContainers({required bool isIOS, bool casting = false}) {
  final containers = isIOS
      ? const ['m4a', 'mp3', 'flac', 'wav', 'hls', 'dash']
      : const ['m4a', 'mp3', 'flac', 'webm', 'ogg', 'wav', 'hls', 'dash'];
  // Receivers get one file from the relay, never a playlist.
  return casting
      ? [
          for (final container in containers)
            if (container != 'hls' && container != 'dash') container,
        ]
      : containers;
}

/// The catalog song [media] streams, rebuilt from its own fields when an
/// entry of an earlier version carries none.
Track? streamedTrack(PlayableMedia media) {
  final track = media.catalogTrack;
  if (track != null) return track;
  final ids = parseStreamSource(media.source);
  if (ids == null) return null;
  final isrc = media.displayMetadata['isrc'];
  return Track(
    id: ids.trackId,
    source: ids.extensionId.isEmpty ? null : ids.extensionId,
    name: media.title,
    artistName: media.artist,
    albumName: media.album,
    albumArtist: media.albumArtist,
    coverUrl: media.artUri,
    isrc: isrc is String ? isrc : null,
    duration: media.duration?.inSeconds ?? 0,
    trackNumber: media.trackNumber,
    discNumber: media.discNumber,
    genre: media.genre,
    explicit: media.explicit ? true : null,
  );
}

/// One question to the streaming extensions.
class SongStreamRequest {
  const SongStreamRequest(this.fields, {required this.providers});

  final Map<String, dynamic> fields;

  /// The extensions that may answer, the first asked first.
  final List<String> providers;

  String get service => fields['service'] as String;

  /// Asks for the song of [media] as a download of it would: from the
  /// download service chosen in the settings, then by the saved rank while
  /// falling back is on. [provider] puts one extension in its place, and
  /// [only] asks no other. [resting] ones that just failed come last, or not
  /// at all while another can answer. Null when no extension streams.
  static SongStreamRequest? of(
    PlayableMedia media, {
    required AppSettings settings,
    required ExtensionState extensions,
    required List<String> containers,
    String quality = '',
    String? provider,
    bool only = false,
    Set<String> resting = const {},
  }) {
    final track = streamedTrack(media);
    final source = parseStreamSource(media.source)?.extensionId;
    if (track == null || source == null) return null;
    final allowed = settings.downloadFallbackExtensionIds;
    final available = extensions.streamProviders();
    final chosen =
        (provider == null ? null : extensions.activeStreamProvider(provider)) ??
        extensions.activeStreamProvider(settings.defaultService);
    if (only && chosen == null) return null;
    final fallback = settings.autoFallback && !only;
    final order = [
      ?chosen,
      if (fallback || chosen == null)
        for (final candidate in available)
          if (candidate.id != chosen?.id &&
              (allowed == null ||
                  allowed.contains(candidate.id) ||
                  // The list names download extensions, so it says nothing
                  // of one that only streams.
                  !candidate.hasDownloadProvider))
            candidate,
    ];
    if (order.isEmpty) return null;
    final ready = [
      for (final candidate in order)
        if (!resting.contains(candidate.id)) candidate,
    ];
    final skipped = fallback && ready.isNotEmpty
        ? [
            for (final candidate in order)
              if (resting.contains(candidate.id)) candidate.id,
          ]
        : const <String>[];
    final first = skipped.isEmpty ? order.first : ready.first;
    return SongStreamRequest(
      _fields(
        track,
        settings,
        source: source,
        duration: media.duration,
        service: first,
        quality: quality,
        fallback: fallback,
        skipped: skipped,
        containers: containers,
      ),
      providers: [
        first.id,
        if (fallback)
          for (final candidate in order)
            if (candidate.id != first.id && !skipped.contains(candidate.id))
              candidate.id,
      ],
    );
  }

  static Map<String, dynamic> _fields(
    Track track,
    AppSettings settings, {
    required String source,
    required Duration? duration,
    required Extension service,
    required String quality,
    required bool fallback,
    required List<String> skipped,
    required List<String> containers,
  }) {
    // The id of a song of this device means nothing to an extension, and
    // can be a path.
    final foreign = (track.source ?? '').toLowerCase() != 'local';
    final fields = DownloadRequestPayload(
      isrc: track.isrc ?? '',
      service: service.id,
      downloadProvider: service.id,
      providerTrackId: foreign ? knownProviderTrackId(track, service.id) : '',
      spotifyId: foreign ? track.id : '',
      trackName: track.name,
      artistName: track.artistName,
      albumName: track.albumName,
      albumArtist:
          DownloadMetadataResolver.albumArtistForMetadata(track, settings) ??
          '',
      outputDir: '',
      filenameFormat: '',
      quality: quality,
      embedMetadata: false,
      embedLyrics: false,
      trackNumber: readPositiveInt(track.trackNumber) ?? 0,
      discNumber: readPositiveInt(track.discNumber) ?? 0,
      totalTracks: track.totalTracks ?? 0,
      totalDiscs: track.totalDiscs ?? 0,
      releaseDate: track.releaseDate ?? '',
      durationMs: duration?.inMilliseconds ?? track.duration * 1000,
      source: source,
      explicit: track.isExplicit,
      albumType: track.albumType ?? '',
      upc: track.upc ?? '',
      deezerId: DownloadMetadataResolver.knownDeezerTrackId(track) ?? '',
      useExtensions: true,
      useFallback: fallback,
      durationRetryExclude: skipped,
      songLinkRegion: settings.songLinkRegion,
    ).toJson();
    // `catalog:id` also goes in the field of its catalog, as a download
    // sends it, and only there when the extension stands for that catalog.
    final separator = foreign ? track.id.indexOf(':') : -1;
    if (separator > 0) {
      final catalog = track.id.substring(0, separator).toLowerCase();
      final field = '${catalog}_id';
      if (fields[field] == '' &&
          !const {'item_id', 'provider_track_id'}.contains(field)) {
        fields[field] = track.id.substring(separator + 1);
        if (service.replacesBuiltInProviders.contains(catalog)) {
          fields['spotify_id'] = '';
        }
      }
    }
    return {...fields, 'stream_containers': containers};
  }
}
