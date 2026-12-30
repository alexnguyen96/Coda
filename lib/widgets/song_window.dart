import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/lock_player_state.dart';
import 'package:mornye/services/lock_player_feed.dart';
import 'package:mornye/utils/text_direction.dart';

/// The song in a window of a few centimetres: its cover, and once words are
/// sung the line and the one after it in the cover's place. It has no
/// buttons, as Android puts its own on the window.
class SongWindow extends StatefulWidget {
  const SongWindow({super.key, required this.feed, this.clock = _now});

  final LockPlayerFeed feed;

  /// Milliseconds since the epoch, as in [LockPlayerState.at].
  final int Function() clock;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  @override
  State<SongWindow> createState() => _SongWindowState();
}

class _SongWindowState extends State<SongWindow> {
  /// A line shows a moment before its first word.
  static const _lead = .1;

  /// The width the sizes below are for; the window can be made larger.
  static const _width = 160.0;

  Timer? _nextLine;

  @override
  void initState() {
    super.initState();
    widget.feed.state.addListener(_refresh);
    widget.feed.lyrics.addListener(_refresh);
  }

  @override
  void dispose() {
    _nextLine?.cancel();
    widget.feed.state.removeListener(_refresh);
    widget.feed.lyrics.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  /// The line sung now and the one after it. Comes back by itself when the
  /// next one starts.
  (String, String?)? _linesNow(LockPlayerState state) {
    _nextLine?.cancel();
    final lyrics = widget.feed.lyrics.value;
    final lines = lyrics.lines;
    if (lines.isEmpty || lyrics.id != state.song?.id) return null;
    final seconds = state.secondsAt(widget.clock()) + _lead;
    final after = lines.indexWhere((line) => line.start > seconds);
    if (after >= 0 && state.speed > 0) {
      final wait = (lines[after].start - seconds) / state.speed;
      _nextLine = Timer(
        Duration(milliseconds: (wait * 1000).ceil() + 1),
        _refresh,
      );
    }
    final now = after < 0 ? lines.length - 1 : after - 1;
    if (now < 0) return null;
    return (lines[now].text, after < 0 ? null : lines[after].text);
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.feed.state.value;
    final song = state.song;
    final lines = _linesNow(state);
    return Material(
      color: const Color(0xFF121212),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: LayoutBuilder(
          builder: (context, room) {
            final unit = (room.maxWidth / _width).clamp(.6, 3.0);
            return Padding(
              padding: EdgeInsets.all(12 * unit),
              child: song == null
                  ? null
                  : lines == null
                  ? _coverPage(song, unit)
                  : _linesPage(song, lines, unit),
            );
          },
        ),
      ),
    );
  }

  Widget _text(
    String text,
    double size, {
    int lines = 1,
    double strength = 1,
    FontWeight weight = FontWeight.w500,
  }) => Text(
    text,
    maxLines: lines,
    overflow: TextOverflow.ellipsis,
    textDirection: strongTextDirection(text),
    style: TextStyle(
      color: const Color(0xFFFFFFFF).withValues(alpha: strength),
      fontSize: size,
      fontWeight: weight,
      height: 1.2,
    ),
  );

  Widget _coverPage(LockPlayerSong song, double unit) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Flexible(child: AspectRatio(aspectRatio: 1, child: _cover(song, unit))),
      SizedBox(height: 10 * unit),
      _text(song.title, 14 * unit, lines: 2, weight: FontWeight.w700),
      if (song.artist.isNotEmpty) ...[
        SizedBox(height: 2 * unit),
        _text(song.artist, 12 * unit, strength: .7),
      ],
    ],
  );

  Widget _cover(LockPlayerSong song, double unit) {
    final none = ColoredBox(
      color: const Color(0xFF2A2A2A),
      child: Icon(
        Icons.music_note,
        size: 48 * unit,
        color: const Color(0x99FFFFFF),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8 * unit),
      child: song.cover.isEmpty
          ? none
          : Image.file(
              File(song.cover),
              fit: BoxFit.cover,
              cacheWidth: 480,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => none,
            ),
    );
  }

  Widget _linesPage(
    LockPlayerSong song,
    (String, String?) lines,
    double unit,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _text(song.title, 12 * unit, strength: .7, weight: FontWeight.w600),
      if (song.artist.isNotEmpty) _text(song.artist, 11 * unit, strength: .5),
      Expanded(
        child: Center(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _text(lines.$1, 18 * unit, lines: 5, weight: FontWeight.w700),
                if (lines.$2 case final next?) ...[
                  SizedBox(height: 10 * unit),
                  _text(next, 14 * unit, lines: 2, strength: .5),
                ],
              ],
            ),
          ),
        ),
      ),
    ],
  );
}
