import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The words of a [LyricMark] and how they are laid out: enough to lay them
/// out again just as they stand there.
@immutable
class LyricWords {
  const LyricWords({
    required this.id,
    required this.text,
    required this.style,
    required this.align,
    required this.direction,
    required this.scaler,
    required this.locale,
  });

  /// Names the line, the same in every view of the lyrics. Null for the whole
  /// lyrics in one text, whose lines go by their place, empty ones left out.
  final Object? id;
  final String text;
  final TextStyle style;
  final TextAlign align;
  final TextDirection direction;
  final TextScaler scaler;
  final Locale? locale;

  /// Where each line is in [text], without the space around it.
  Map<Object, TextRange> get lines {
    TextRange? trimmed(int start, int end) {
      final line = text.substring(start, end);
      final words = line.trim();
      if (words.isEmpty) return null;
      final from = start + line.indexOf(words);
      return TextRange(start: from, end: from + words.length);
    }

    if (id case final id?) {
      return {id: ?trimmed(0, text.length)};
    }
    final found = <Object, TextRange>{};
    var at = 0;
    for (final line in text.split('\n')) {
      if (trimmed(at, at + line.length) case final range?) {
        found[found.length] = range;
      }
      at += line.length + 1;
    }
    return found;
  }

  @override
  bool operator ==(Object other) =>
      other is LyricWords &&
      other.id == id &&
      other.text == text &&
      other.style == style &&
      other.align == align &&
      other.direction == direction &&
      other.scaler == scaler &&
      other.locale == locale;

  @override
  int get hashCode =>
      Object.hash(id, text, style, align, direction, scaler, locale);
}

/// The marked words under one [LyricMarksScope].
class LyricMarks {
  final _marks = <RenderLyricMark>{};

  /// Those laid out by now.
  Iterable<RenderLyricMark> get placed =>
      _marks.where((mark) => mark.attached && mark.hasSize);

  /// The names of the lines here.
  Set<Object> get ids => {for (final mark in placed) ...mark.words.lines.keys};
}

/// Collects the marks below it, for a player that moves the words of one view
/// of its lyrics to their place in another.
class LyricMarksScope extends InheritedWidget {
  const LyricMarksScope({super.key, required this.marks, required super.child});

  final LyricMarks marks;

  @override
  bool updateShouldNotify(LyricMarksScope oldWidget) =>
      marks != oldWidget.marks;
}

/// Tells the [LyricMarksScope] over it, if there is one, where [child] has the
/// words of a line. The child is the text alone, as wide as it was laid out.
class LyricMark extends StatelessWidget {
  const LyricMark({
    super.key,
    required this.id,
    required this.text,
    required this.style,
    required this.align,
    this.direction,
    this.opacity = 1,
    required this.child,
  });

  /// See [LyricWords.id].
  final Object? id;
  final String text;
  final TextStyle? style;
  final TextAlign align;
  final TextDirection? direction;

  /// How much of the style's color something over the line lets through.
  final double opacity;
  final Widget child;

  /// The name of a line of timed lyrics.
  static Object lineId(Duration time, String text) => (time, text.trim());

  /// The name of what stands under the line [id].
  static Object? under(Object? id, {required bool translation}) =>
      id == null ? null : (id, translation);

  @override
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<LyricMarksScope>();
    if (scope == null) return child;
    var style = DefaultTextStyle.of(context).style.merge(this.style);
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return _Mark(
      marks: scope.marks,
      words: LyricWords(
        id: id,
        text: text,
        style: style,
        align: align,
        direction: direction ?? Directionality.of(context),
        scaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      ),
      opacity: opacity,
      child: child,
    );
  }
}

class _Mark extends SingleChildRenderObjectWidget {
  const _Mark({
    required this.marks,
    required this.words,
    required this.opacity,
    required super.child,
  });

  final LyricMarks marks;
  final LyricWords words;
  final double opacity;

  @override
  RenderLyricMark createRenderObject(BuildContext context) =>
      RenderLyricMark(marks, words, opacity);

  @override
  void updateRenderObject(BuildContext context, RenderLyricMark renderObject) =>
      renderObject
        ..marks = marks
        ..words = words
        ..opacity = opacity;
}

class RenderLyricMark extends RenderProxyBox {
  RenderLyricMark(this._marks, this.words, this.opacity);

  LyricWords words;
  double opacity;

  LyricMarks _marks;
  set marks(LyricMarks value) {
    if (identical(value, _marks)) return;
    _marks._marks.remove(this);
    _marks = value;
    if (attached) _marks._marks.add(this);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _marks._marks.add(this);
  }

  @override
  void detach() {
    _marks._marks.remove(this);
    super.detach();
  }
}
