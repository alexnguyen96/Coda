import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTheme;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show FlexParentData, RenderFlex;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/runtime_profile_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/song_lyrics_offset_provider.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/utils/lyrics_timeline.dart';
import 'package:mornye/utils/playback_seek_preview.dart';
import 'package:mornye/utils/text_direction.dart';
import 'package:mornye/widgets/coda/coda_status_strip.dart';
import 'package:mornye/widgets/lyric_mark.dart';
import 'package:mornye/widgets/lyrics_text_scale.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/player_lyrics_section.dart';
import 'package:mornye/widgets/settled_blur.dart';

/// iOS 9's lyrics: plain white lines, one under the other, in the cover's own
/// place over [CodaCoverLyricsGround]. A tap anywhere takes them away.
///
/// The first one is level with the button that closes the player. Lines stand
/// apart and the parts of one that wraps close together, which is what tells
/// where each ends. Nothing marks the line being sung. Timed lyrics open at it and stay with
/// it until a finger scrolls them.
class CodaCoverLyrics extends StatelessWidget {
  const CodaCoverLyrics({
    super.key,
    required this.metadata,
    required this.seekPreview,
    required this.onClose,
  });

  final PlayerMetadataController metadata;
  final PlaybackSeekPreview seekPreview;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final paper = context.isPaper;
    final dark = MornyeTheme.fromContext(
      context,
      brightness: paper ? Brightness.light : Brightness.dark,
    );
    final ink = paper ? Colors.black : Colors.white;
    final scheme = dark.colorScheme.copyWith(
      onSurface: ink,
      onSurfaceVariant: ink.withValues(alpha: paper ? 1 : 0.8),
    );
    return Semantics(
      onTapHint: context.l10n.nowPlayingBackToPlayer,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onClose,
        child: Theme(
          data: dark.copyWith(colorScheme: scheme),
          // The spinner goes by this one.
          child: CupertinoTheme(
            data: CupertinoTheme.of(
              context,
            ).copyWith(brightness: dark.brightness),
            child: ListenableBuilder(
              listenable: metadata,
              builder: (context, _) {
                final waits = metadata.loading || metadata.searchingOnline;
                // The lyrics page knows how to wait, to say that there are
                // none and to look for some.
                if (waits || metadata.lyrics.isEmpty) {
                  return PlayerLyricsSection(
                    metadata: metadata,
                    seekPreview: seekPreview,
                    colorScheme: scheme,
                    isActive: true,
                  );
                }
                return _Lines(
                  key: ValueKey(metadata.item?.id),
                  metadata: metadata,
                  seekPreview: seekPreview,
                  ink: ink,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The cover with only its colors left, dark enough for white words. Paper
/// has the bare page.
class CodaCoverLyricsGround extends ConsumerWidget {
  const CodaCoverLyricsGround({super.key, required this.artUri});

  final String? artUri;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (context.isPaper) return const ColoredBox(color: Colors.white);
    const shade = Color(0x99000000);
    if (artUri == null || ref.watch(lowEndDeviceProvider)) {
      return ColoredBox(
        color: Color.alphaBlend(shade, watchCodaWash(context, ref).accent),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: SettledBlur(
            sigma: 44,
            child: PlayerArtwork(
              artUri: artUri,
              colorScheme: Theme.of(context).colorScheme,
              cacheWidth: 96,
            ),
          ),
        ),
        const ColoredBox(color: shade),
      ],
    );
  }
}

class _Lines extends ConsumerStatefulWidget {
  const _Lines({
    super.key,
    required this.metadata,
    required this.seekPreview,
    required this.ink,
  });

  final PlayerMetadataController metadata;
  final PlaybackSeekPreview seekPreview;
  final Color ink;

  @override
  ConsumerState<_Lines> createState() => _LinesState();
}

class _LinesState extends ConsumerState<_Lines> {
  /// How long lyrics stay where a finger left them.
  static const _rest = Duration(seconds: 6);

  final _scroll = ScrollController();
  final _column = GlobalKey();

  ParsedLyrics? _source;
  int? _offsetMs;
  List<LyricLine> _lines = const [];
  bool _timed = false;
  int _at = -1;
  bool _held = false;
  Timer? _resting;

  @override
  void initState() {
    super.initState();
    widget.seekPreview.addListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow(opening: true);
    });
  }

  @override
  void didUpdateWidget(_Lines oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.seekPreview == widget.seekPreview) return;
    oldWidget.seekPreview.removeListener(_follow);
    widget.seekPreview.addListener(_follow);
  }

  @override
  void dispose() {
    widget.seekPreview.removeListener(_follow);
    _resting?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _read(ParsedLyrics lyrics, int offsetMs) {
    if (identical(lyrics, _source) && offsetMs == _offsetMs) return;
    _source = lyrics;
    _offsetMs = offsetMs;
    _timed = lyrics.synced && lyrics.lines.isNotEmpty;
    if (_timed) {
      // A pause leaves an empty line, which parts the verses.
      _lines = lyricsTimelineWithGaps(
        lyricsShiftedBy(lyrics.lines, Duration(milliseconds: offsetMs)),
      );
      return;
    }
    final lines = lyrics.lines;
    final adds = lines.any(
      (line) => line.romanization != null || line.translation != null,
    );
    _lines = adds || lyrics.plainText.trim().isEmpty
        ? lines
        : [
            for (final text in _versesOf(
              lyrics.plainText,
              widget.metadata.rawLyrics,
            ))
              LyricLine(time: Duration.zero, text: text),
          ];
  }

  /// The lines of [plain], parted into verses where [raw], which it was read
  /// from, has empty lines between the same words.
  static List<String> _versesOf(String plain, String raw) {
    List<String> trimmed(String text) => [
      for (final line in text.split('\n')) line.trim(),
    ];
    bool sung(String line) => line.isNotEmpty;
    final lines = trimmed(plain.trim());
    final verses = trimmed(raw.trim());
    if (!listEquals(lines.where(sung).toList(), verses.where(sung).toList())) {
      return lines;
    }
    return [
      for (final (i, line) in verses.indexed)
        if (sung(line) || sung(verses[i - 1])) line,
    ];
  }

  /// The middle of a line and how high it is, in the scrolled column.
  ({double middle, double height})? _placeOf(int index) {
    final column = _column.currentContext?.findRenderObject();
    if (column is! RenderFlex || !column.hasSize) return null;
    var child = column.firstChild;
    for (var i = 0; i < index && child != null; i++) {
      child = column.childAfter(child);
    }
    if (child == null) return null;
    final top = (child.parentData! as FlexParentData).offset.dy;
    return (middle: top + child.size.height / 2, height: child.size.height);
  }

  void _follow({bool opening = false}) {
    if (!mounted || !_timed || _held || !_scroll.hasClients) return;
    final Duration position =
        widget.seekPreview.value ?? ref.read(playbackPositionProvider);
    final at = LyricsParser.activeIndex(_lines, position);
    if (at == _at || at < 0) return;
    _at = at;
    final place = _placeOf(at);
    if (place == null) return;
    final view = _scroll.position;
    final room = view.viewportDimension;
    final top = _scroll.offset;
    final paper = context.isPaper;
    // E-ink turns a page instead of moving with each line.
    if (paper &&
        !opening &&
        place.middle - place.height > top &&
        place.middle + place.height < top + room) {
      return;
    }
    final goal = (place.middle - room * (paper ? 0.15 : 0.42)).clamp(
      view.minScrollExtent,
      view.maxScrollExtent,
    );
    if (opening || MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(goal);
    } else {
      unawaited(
        _scroll.animateTo(
          goal,
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeInOut,
        ),
      );
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _resting?.cancel();
      _held = true;
    } else if (notification is ScrollEndNotification && _held) {
      _resting?.cancel();
      _resting = Timer(_rest, () => _held = false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final (:pronounced, :translated) = ref.watch(
      settingsProvider.select(
        (s) => (
          pronounced: s.playerShowPronunciation,
          translated: s.playerShowTranslation,
        ),
      ),
    );
    ref.watch(
      settingsProvider.select(
        (s) => (s.lyricsRomanize, s.lyricsRomanizedMainLine, s.locale),
      ),
    );
    ref.watch(lyricsTranslationProvider.select((state) => state.results));
    _read(
      ref
          .read(lyricsTranslationProvider.notifier)
          .shown(widget.metadata.lyrics),
      ref.watch(
        lyricsOffsetMsForSongProvider(
          songLyricsOffsetKeyOf(widget.metadata.item),
        ),
      ),
    );
    ref.listen(playbackPositionProvider, (_, _) => _follow());
    return LayoutBuilder(
      builder: (context, box) {
        final size = (box.maxWidth * 0.0435).clamp(14.0, 22.0);
        final style = Theme.of(context).textTheme.bodyLarge!.copyWith(
          fontSize: size,
          height: 1.24,
          letterSpacing: 0,
          fontWeight: context.isPaper ? FontWeight.w500 : FontWeight.w400,
          color: widget.ink,
        );
        final quiet = style.copyWith(
          fontSize: size * 0.8,
          color: context.isPaper ? null : widget.ink.withValues(alpha: 0.72),
        );
        // As the large lyrics name them, by time or by place.
        var place = 0;
        Object? nameOf(LyricLine line) => _timed
            ? LyricMark.lineId(line.time, line.text)
            : line.text.trim().isEmpty
            ? null
            : place++;
        // Clear of the button in the corner, at both sides.
        final side = math.max(42.0, box.maxWidth * 0.11);
        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: LyricsTextScale(
            child: SingleChildScrollView(
              key: const ValueKey('coda-cover-lyrics'),
              primary: false,
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(side, 10, side, 30),
              child: Column(
                key: _column,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line in _lines)
                    _Line(
                      id: nameOf(line),
                      line: line,
                      style: style,
                      quiet: quiet,
                      pronounced: pronounced,
                      translated: translated,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({
    required this.id,
    required this.line,
    required this.style,
    required this.quiet,
    required this.pronounced,
    required this.translated,
  });

  /// The line's name for a [LyricMark].
  final Object? id;
  final LyricLine line;
  final TextStyle style;
  final TextStyle quiet;
  final bool pronounced;
  final bool translated;

  @override
  Widget build(BuildContext context) {
    Widget text(Object? id, String text, TextStyle style) {
      final words = Text(
        text,
        textAlign: TextAlign.center,
        textDirection: strongTextDirection(text),
        style: style,
      );
      return id == null
          ? words
          : LyricMark(
              id: id,
              text: text,
              style: style,
              align: TextAlign.center,
              direction: strongTextDirection(text),
              child: words,
            );
    }

    final under = [
      if (pronounced) (line.romanization?.trim() ?? '', false),
      if (translated) (line.translation?.trim() ?? '', true),
    ].where((words) => words.$1.isNotEmpty);
    final words = line.text.trim();
    // Between two verses.
    if (words.isEmpty && under.isEmpty) {
      return SizedBox(height: _apart + (style.fontSize ?? 17) * 0.8);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: _apart / 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          text(id, words, style),
          for (final (words, translation) in under)
            text(LyricMark.under(id, translation: translation), words, quiet),
        ],
      ),
    );
  }

  /// From one line to the next.
  static const _apart = 7.0;
}
