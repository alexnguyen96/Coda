part of 'music_player_service.dart';

/// What the current song is read from now, for work beside its playback.
extension MusicPlayerSound on MusicPlayerHandler {
  /// A file, a document, a `network://` song or an address of this device;
  /// null while nothing plays from here.
  String? get soundSource {
    final media = _current;
    if (media == null || _cast.active) return null;
    if (NetworkAudioAnalysisInput.isNetwork(media.source)) return media.source;
    return _failures._startedMedia?.id == media.id
        ? _failures._startedPath
        : null;
  }
}

/// Catalog songs that stream from extensions: opening them, closing what no
/// deck plays any more, and finding the next ones ahead of time.
class _MusicSongs {
  _MusicSongs(this.handler);

  final MusicPlayerHandler handler;

  /// The addresses the gateway opened, each for one deck: the same song can
  /// play now and be prepared to follow itself.
  final _addresses = <String>{};

  /// What the songs opened last stream from, by their source: a copy made
  /// of a stream plays in place of its address.
  final _streams = <String, SongStream>{};
  ({String source, Object error})? _failure;

  StreamGateway get _gateway => handler._dependencies.streamGateway;
  SongStreamGateway? get _songGateway => switch (_gateway) {
    final SongStreamGateway gateway => gateway,
    _ => null,
  };

  /// The file [media] plays from in place of its stream, once the user has
  /// one; null while there is none.
  Future<String?> downloaded(PlayableMedia media) async {
    final track = media.catalogTrack;
    if (track == null) return null;
    try {
      return await handler._dependencies.songFile(track, handler._settings);
    } catch (_) {
      // The song streams while the Library cannot be read.
      return null;
    }
  }

  /// The stream that plays again for [media], a download of a catalog song
  /// whose file is gone; null for anything else.
  Future<PlayableMedia?> streamsAgain(PlayableMedia media) async {
    final song = media.streamedAgain;
    return song == null || await fileExists(media.source) ? null : song;
  }

  /// A new address an engine opens for [media]; null when no source has the
  /// song ([failureOf] tells why).
  Future<String?> open(PlayableMedia media) async {
    _failure = null;
    _songGateway?.casting = handler._cast.active;
    try {
      final address = await _gateway.open(media);
      if (handler._disposed) {
        unawaited(_close(address));
        return null;
      }
      _addresses.add(address);
      _streams.remove(media.source);
      if (_songGateway?.songAt(address) case final stream?) {
        _streams[media.source] = stream;
        if (_streams.length > 4) _streams.remove(_streams.keys.first);
      }
      return address;
    } catch (error) {
      _failure = (source: media.source, error: error);
      _log.w('A song could not be streamed: $error');
      return null;
    }
  }

  /// Why [open] found nothing for [media], or for the stream its missing
  /// download stood for.
  Object? failureOf(PlayableMedia media) {
    final failure = _failure;
    return failure != null &&
            (failure.source == media.source ||
                failure.source == media.originSource)
        ? failure.error
        : null;
  }

  /// The codec at [address] when it decides which engine opens it: a file's
  /// container alone does not name these.
  String? codecOf(String address) {
    final codec = _songGateway?.songAt(address)?.codec;
    return const {
          'ac3',
          'eac3',
          'ac4',
          'alac',
        }.contains(normalizeAudioFormatValue(codec))
        ? codec
        : null;
  }

  /// How long the song [media] at [address] plays, which not every engine
  /// measures; null for anything but a stream.
  Duration? lengthOf(PlayableMedia media, String address) {
    final stream = _songGateway?.songAt(address);
    return stream == null ? null : stream.duration ?? media.duration;
  }

  /// The file with all of what plays from [path], which may be a stream;
  /// null while there is none.
  String? fileAt(String path) =>
      _MusicFormats._isUrl(path) ? _songGateway?.fileAt(path) : path;

  /// Whether all of [media] will be in a file soon.
  bool arriving(PlayableMedia media) =>
      media.isStreamed && (_songGateway?.arriving(media) ?? false);

  /// Ends the stream at [address], unless it is what plays.
  void close(String? address) {
    if (address == handler._failures._startedPath) return;
    if (_addresses.remove(address)) unawaited(_close(address!));
  }

  /// Ends every stream but the one playing, the one that fades out and the
  /// one prepared to follow, or [all] of them.
  void release({bool all = false}) {
    if (all) {
      handler._failures.forgetStarted();
      _songGateway
        ?..abandon()
        ..prepareAhead(const []);
    }
    for (final address in _addresses.toList()) {
      if (!{
        handler._gapless._nextPath,
        ...handler._autoMix.addresses,
      }.contains(address)) {
        close(address);
      }
    }
  }

  Future<void> _close(String address) => _gateway
      .close(address)
      .catchError((Object error) => _log.w('Could not close a stream: $error'));

  /// Another song was asked for: nobody waits for the others.
  void abandon({required String keep}) => _songGateway?.abandon(keep: keep);

  /// How many songs after the current one are looked up ahead of time.
  int get ahead => _songGateway?.songsAhead ?? 0;

  void prepareAhead(List<PlayableMedia> songs) =>
      _songGateway?.prepareAhead(songs);

  /// An engine could not play [address]; opening the song again looks for
  /// another one.
  void reject(String? address) {
    if (address != null) _songGateway?.reject(address);
  }

  /// Shows in its details what the current song [media], playing from
  /// [path], streams from.
  void publishStream(PlayableMedia media, String? path) {
    final item = handler.mediaItem.value;
    final streams =
        path != null &&
        (_addresses.contains(path) || handler._formats.owns(path));
    final stream = streams
        ? _streams[media.isStreamed ? media.source : media.originSource]
        : null;
    if (stream == null || item == null) return;
    handler.mediaItem.add(
      item.copyWith(
        duration: item.duration ?? stream.duration,
        extras: {
          ...?item.extras,
          ...stream.audioDetails,
          SongStreamInfo.key: SongStreamInfo.of(stream).toJson(),
        },
      ),
    );
  }

  /// Whether the system can have closed the address that plays: iOS does so
  /// while the app is suspended, which only happens to a paused song.
  bool get canLoseAddress =>
      handler._dependencies.isIOS &&
      _songGateway != null &&
      handler._failures._startedPath != null;

  Future<bool> lostAddress() async {
    final address = handler._failures._startedPath;
    if (address == null) return false;
    final lost = await _songGateway?.lost(address) ?? false;
    if (lost) _log.w('The stream address is gone; loading the song again');
    return lost;
  }
}
