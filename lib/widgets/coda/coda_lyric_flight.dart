import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:mornye/widgets/lyric_mark.dart';

/// The small lyrics on the cover and the large ones on their own page as the
/// two ends of one movement: the same words grow from one place to the other.
class CodaLyricFlight {
  final small = LyricMarks();
  final large = LyricMarks();

  /// Where each of the two shows its words, on the flight's own page.
  Rect smallRoom = Rect.zero;
  Rect largeRoom = Rect.zero;

  /// Whether both have a line in common by now.
  bool get ready => small.ids.intersection(large.ids).isNotEmpty;

  /// How far the large lyrics have taken over at the end of the way, where
  /// the flying words stand on their own.
  static const landing = Interval(0.96, 1);
}

/// Draws the words between their two places. It lies over the whole player and
/// takes no touches.
class CodaLyricFlightView extends LeafRenderObjectWidget {
  const CodaLyricFlightView({
    super.key,
    required this.flight,
    required this.progress,
    this.smallInk,
  });

  final CodaLyricFlight flight;

  /// 0 with the small lyrics, 1 with the large ones.
  final Animation<double> progress;

  /// Another color for the small words, which are white over a dark cover.
  final Color? smallInk;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFlight(flight, progress, smallInk);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderFlight)
        ..flight = flight
        ..progress = progress
        ..smallInk = smallInk;
}

/// Words that stay on one row at both ends, as one piece.
class _Piece {
  _Piece({
    required this.small,
    required this.large,
    required this.smallWords,
    required this.largeWords,
    required this.turns,
  });

  /// Its place in the laid out lyrics at each end. A line the large lyrics do
  /// not have yet has none there.
  final Rect small;
  final Rect? large;
  final TextPainter smallWords;
  final TextPainter? largeWords;

  /// Whether it is on another row of its line at the other end. Such words
  /// would cross those before them, so they fade over where the line turns.
  final bool turns;

  void dispose() {
    smallWords.dispose();
    largeWords?.dispose();
  }
}

/// A line's pieces, and what they were made from.
class _Line {
  _Line(this.made, this.pieces);

  final Object made;
  final List<_Piece> pieces;
}

/// Where a line is at one end.
typedef _End = ({RenderLyricMark mark, TextRange range});

class _RenderFlight extends RenderBox {
  _RenderFlight(this.flight, this._progress, this._smallInk);

  CodaLyricFlight flight;

  Animation<double> _progress;
  set progress(Animation<double> value) {
    if (value == _progress) return;
    if (attached) _progress.removeListener(markNeedsPaint);
    _progress = value;
    if (attached) _progress.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  Color? _smallInk;
  set smallInk(Color? value) {
    if (value == _smallInk) return;
    _smallInk = value;
    markNeedsPaint();
  }

  final _pages = <(LyricWords, double), TextPainter>{};
  final _lines = <Object, _Line>{};

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _progress.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    for (final page in _pages.values) {
      page.dispose();
    }
    for (final line in _lines.values) {
      for (final piece in line.pieces) {
        piece.dispose();
      }
    }
    super.dispose();
  }

  @override
  bool get sizedByParent => true;

  @override
  bool get isRepaintBoundary => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => false;

  static TextPainter _lay(LyricWords words, String text, Color? ink) =>
      TextPainter(
        text: TextSpan(
          text: text,
          style: ink == null ? words.style : words.style.copyWith(color: ink),
        ),
        textAlign: words.align,
        textDirection: words.direction,
        textScaler: words.scaler,
        locale: words.locale,
      );

  /// The whole text of a mark as it is laid out there.
  TextPainter _pageOf(RenderLyricMark mark) => _pages.putIfAbsent((
    mark.words,
    mark.size.width,
  ), () => _lay(mark.words, mark.words.text, null)..layoutAcross(mark.size));

  static Rect _boxOf(TextPainter page, int start, int end) => page
      .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
      .map((box) => box.toRect())
      .fold<Rect?>(null, (all, box) => all?.expandToInclude(box) ?? box)!;

  /// Where the rows of a line end, counted from its start.
  static Iterable<int> _rowsOf(TextPainter page, TextRange line) sync* {
    final text = page.plainText;
    var at = line.start;
    while (at < line.end) {
      var next = page.getLineBoundary(TextPosition(offset: at)).end;
      while (next < line.end && text[next].trim().isEmpty) {
        next++;
      }
      at = math.min(math.max(next, at + 1), line.end);
      yield at - line.start;
    }
  }

  List<_Piece> _piecesOf(Object id, _End small, _End? large) {
    final opacity = large?.mark.opacity;
    final made = (
      small.mark.words,
      small.mark.size.width,
      large?.mark.words,
      large?.mark.size.width,
      opacity,
      _smallInk,
    );
    final known = _lines[id];
    if (known != null && known.made == made) return known.pieces;
    known?.pieces.forEach(_drop);
    final smallPage = _pageOf(small.mark);
    final largePage = large == null ? null : _pageOf(large.mark);
    final text = small.range.textInside(small.mark.words.text);
    final ends = {
      ..._rowsOf(smallPage, small.range),
      if (large != null) ..._rowsOf(largePage!, large.range),
    }.toList()..sort();
    final pieces = <_Piece>[];
    var from = 0;
    var smallRow = 0;
    var largeRow = 0;
    for (final to in ends) {
      final words = text.substring(from, to).trimRight();
      if (words.isNotEmpty) {
        final end = from + words.length;
        Color? faded;
        if (large != null) {
          final ink = large.mark.words.style.color!;
          faded = ink.withValues(alpha: ink.a * opacity!);
        }
        final smallBox = _boxOf(
          smallPage,
          small.range.start + from,
          small.range.start + end,
        );
        final largeBox = large == null
            ? null
            : _boxOf(
                largePage!,
                large.range.start + from,
                large.range.start + end,
              );
        if (pieces.lastOrNull case final last?) {
          if (smallBox.top > last.small.center.dy) smallRow++;
          if (largeBox != null && largeBox.top > last.large!.center.dy) {
            largeRow++;
          }
        }
        pieces.add(
          _Piece(
            small: smallBox,
            large: largeBox,
            turns: large != null && smallRow != largeRow,
            smallWords: _lay(small.mark.words, words, _smallInk)..layout(),
            largeWords: large == null
                ? null
                : (_lay(large.mark.words, words, faded)..layout()),
          ),
        );
      }
      from = to;
    }
    _lines[id] = _Line(made, pieces);
    return pieces;
  }

  static void _drop(_Piece piece) => piece.dispose();

  static Map<Object, _End> _endsOf(LyricMarks marks) => {
    for (final mark in marks.placed)
      for (final MapEntry(key: id, value: range) in mark.words.lines.entries)
        id: (mark: mark, range: range),
  };

  /// Draws [words] so that they fill [place].
  static void _draw(Canvas canvas, TextPainter words, Rect place) {
    final own = _boxOf(words, 0, words.plainText.length);
    if (own.isEmpty) return;
    canvas
      ..save()
      ..translate(place.left, place.top)
      ..scale(place.width / own.width, place.height / own.height)
      ..translate(-own.left, -own.top);
    words.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final t = _progress.value;
    final room = Rect.lerp(flight.smallRoom, flight.largeRoom, t)!;
    if (room.isEmpty) return;
    final smalls = _endsOf(flight.small);
    final larges = _endsOf(flight.large);
    // One turns into the other in the middle, where both are nearly whole:
    // the words never thin out on the way.
    final landed = 1 - CodaLyricFlight.landing.transform(t);
    final smallShown = 1 - const Interval(0.3, 0.85).transform(t);
    final largeShown = const Interval(0.1, 0.65).transform(t) * landed;
    // Words that change rows are gone before they come up in the new one.
    final smallTurning = 1 - const Interval(0, 0.35).transform(t);
    final largeTurning = const Interval(0.4, 0.85).transform(t) * landed;

    final toHere = <RenderLyricMark, Matrix4>{};
    Rect place(_End end, Rect box) => MatrixUtils.transformRect(
      toHere[end.mark] ??= end.mark.getTransformTo(this),
      box,
    );

    // Whether any of a line shows at its end, so that only those are laid out.
    bool shows(_End end, Rect room) {
      final all = end.mark.words.id != null;
      final line = all
          ? Offset.zero & end.mark.size
          : _boxOf(_pageOf(end.mark), end.range.start, end.range.end);
      return place(end, line).overlaps(room);
    }

    final drawn = <(Rect, _Piece)>[];
    final leaving = <(Rect, _Piece)>[];
    final coming = <(Rect, _Piece)>[];
    final met = <({Rect small, Rect large, double grow, bool fromRight})>[];
    final alone = <(_End, List<_Piece>)>[];
    for (final MapEntry(key: id, value: small) in smalls.entries) {
      var large = larges[id];
      if (large != null &&
          large.range.textInside(large.mark.words.text) !=
              small.range.textInside(small.mark.words.text)) {
        large = null;
      }
      if (!shows(small, flight.smallRoom) &&
          (large == null || !shows(large, flight.largeRoom))) {
        continue;
      }
      final pieces = _piecesOf(id, small, large);
      if (pieces.isEmpty) continue;
      if (large == null) {
        alone.add((small, pieces));
        continue;
      }
      Rect? smallAll;
      Rect? largeAll;
      final smallFirst = place(small, pieces.first.small);
      final largeFirst = place(large, pieces.first.large!);
      if (smallFirst.isEmpty || largeFirst.isEmpty) continue;
      final first = Rect.lerp(smallFirst, largeFirst, t)!;
      // Where a piece is while its line stands as at one end, at the size and
      // place it has now.
      Rect along(Rect piece, Rect end) {
        final across = first.width / end.width;
        final down = first.height / end.height;
        return Rect.fromLTWH(
          first.left + (piece.left - end.left) * across,
          first.top + (piece.top - end.top) * down,
          piece.width * across,
          piece.height * down,
        );
      }

      for (final piece in pieces) {
        final from = place(small, piece.small);
        final to = place(large, piece.large!);
        smallAll = smallAll?.expandToInclude(from) ?? from;
        largeAll = largeAll?.expandToInclude(to) ?? to;
        if (piece.turns) {
          leaving.add((along(from, smallFirst), piece));
          coming.add((along(to, largeFirst), piece));
        } else {
          drawn.add((Rect.lerp(from, to, t)!, piece));
        }
      }
      met.add((
        small: smallAll!,
        large: largeAll!,
        grow: largeFirst.height / smallFirst.height,
        fromRight: large.mark.words.direction == TextDirection.rtl,
      ));
    }
    if (met.isEmpty) return;

    // The large lyrics only have the lines near their page. The others go off
    // with the nearest one they have, as far as its words grow.
    for (final (small, pieces) in alone) {
      for (final piece in pieces) {
        final from = place(small, piece.small);
        double away(Rect line) => (line.center.dy - from.center.dy).abs();
        final near = met.reduce(
          (a, b) => away(a.small) <= away(b.small) ? a : b,
        );
        final above = from.center.dy < near.small.center.dy;
        final grow = near.grow;
        final width = from.width * grow;
        final top = above
            ? near.large.top - (near.small.top - from.top) * grow
            : near.large.bottom + (from.top - near.small.bottom) * grow;
        final to = Rect.fromLTWH(
          near.fromRight ? near.large.right - width : near.large.left,
          top,
          width,
          from.height * grow,
        );
        drawn.add((Rect.lerp(from, to, t)!, piece));
      }
    }

    final canvas = context.canvas
      ..save()
      ..translate(offset.dx, offset.dy)
      ..clipRect(room);
    void layer(
      double shown,
      List<(Rect, _Piece)> drawn,
      TextPainter? Function(_Piece piece) words,
    ) {
      if (shown <= 0 || drawn.isEmpty) return;
      if (shown < 1) {
        canvas.saveLayer(room, Paint()..color = Color.fromRGBO(0, 0, 0, shown));
      }
      for (final (place, piece) in drawn) {
        if (words(piece) case final words? when place.overlaps(room)) {
          _draw(canvas, words, place);
        }
      }
      if (shown < 1) canvas.restore();
    }

    layer(smallTurning, leaving, (piece) => piece.smallWords);
    layer(smallShown, drawn, (piece) => piece.smallWords);
    layer(largeTurning, coming, (piece) => piece.largeWords);
    layer(largeShown, drawn, (piece) => piece.largeWords);
    canvas.restore();
  }
}

extension on TextPainter {
  void layoutAcross(Size size) =>
      layout(minWidth: size.width, maxWidth: size.width);
}
