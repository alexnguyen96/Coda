import 'package:flutter/foundation.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/streaming/song_stream.dart';

/// What a live stream last announced about itself.
@immutable
class LiveStreamInfo {
  const LiveStreamInfo({required this.mediaId, this.title, this.station});

  /// The queue item the stream plays for.
  final String mediaId;

  /// The song or show on air, as the stream words it.
  final String? title;

  /// The station name the stream itself reports.
  final String? station;

  @override
  bool operator ==(Object other) =>
      other is LiveStreamInfo &&
      other.mediaId == mediaId &&
      other.title == title &&
      other.station == station;

  @override
  int get hashCode => Object.hash(mediaId, title, station);
}

/// Opens remote streams for the player: stations, streamed episodes and
/// catalog songs.
abstract interface class StreamGateway {
  /// The URL an engine opens for [media]: a loopback relay where the engine
  /// cannot open the stream itself, else the stream's own address.
  Future<String> open(PlayableMedia media);

  /// Ends the relay of [mediaId], if one runs; of a catalog song, the one
  /// at the address [open] returned, as the same song can run twice.
  Future<void> close(String mediaId);

  /// The stream now relayed, as it last described itself.
  ValueListenable<LiveStreamInfo?> get live;
}

/// A gateway that finds where catalog songs ([PlayableMedia.isStreamed])
/// stream from. Its `open` throws [SongStreamException] for a song that no
/// extension has.
abstract interface class SongStreamGateway implements StreamGateway {
  /// Whether a cast device plays the songs opened from now on.
  set casting(bool value);

  /// How many of the next songs [prepareAhead] takes.
  int get songsAhead;

  /// Finds the addresses of [songs], the next ones to play, ahead of time,
  /// in place of the songs named before. Some are read whole then too.
  void prepareAhead(List<PlayableMedia> songs);

  /// Nobody waits for `open` any more, but for the song [keep]; a song also
  /// named to [prepareAhead] is found all the same.
  void abandon({String? keep});

  /// What the song at [address] plays from; null when it runs no more.
  SongStream? songAt(String address);

  /// The file that has all of the song at [address]; null until there is one.
  String? fileAt(String address);

  /// Whether all of [song] is on its way to a file, ahead of its turn.
  bool arriving(PlayableMedia song);

  /// An engine could not play the song at [address]: opening it again looks
  /// for another one.
  void reject(String address);

  /// Whether [address], one `open` returned for any stream, leads nowhere
  /// any more, as after the system suspended the app and closed it.
  Future<bool> lost(String address);
}

/// Hands every stream to the engine as it is.
class DirectStreamGateway implements StreamGateway {
  DirectStreamGateway();

  final _live = ValueNotifier<LiveStreamInfo?>(null);

  @override
  Future<String> open(PlayableMedia media) async => media.isStreamed
      ? throw const SongStreamException(SongStreamFailure.noProvider)
      : media.source;

  @override
  Future<void> close(String mediaId) async {}

  @override
  ValueListenable<LiveStreamInfo?> get live => _live;
}
