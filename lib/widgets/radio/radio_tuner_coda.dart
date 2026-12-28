part of 'radio_tuner.dart';

/// The Coda look of the tuner: a radio's face. The star that saves the
/// station stands over its frequency in large thin figures, or its name
/// where it has none, with what it plays under it. Then the menu, the saved
/// stations and Share, the dial with its red needle, the transport and the
/// phone's volume.
abstract final class _CodaFace {
  /// The room of the figures.
  static double display(bool compact) => compact ? 88 : 116;
  static double dial(bool compact) => compact ? 92 : 112;

  static const nameSize = 25.0;
  static const lineSize = 17.0;

  /// A short screen, as the Mudita Kompakt's, packs the face closer.
  static bool compact(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 640;

  /// The two lines under the figures, for the listener's text size.
  static double lines(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return (scaler.scale(nameSize) * 1.25 + scaler.scale(lineSize) * 1.35)
        .ceilToDouble();
  }

  static double station(BuildContext context) =>
      display(compact(context)) + 6 + lines(context);
}

extension _CodaRadioTuner on _RadioTunerState {
  Widget _codaFace(
    BuildContext context,
    PageController controller,
    double width,
  ) {
    final compact = _CodaFace.compact(context);
    final gap = compact ? 6.0 : 14.0;
    Widget here(Widget Function(RadioStation station) build) =>
        ValueListenableBuilder<int>(
          valueListenable: _page,
          builder: (context, page, _) => build(_stationAt(page)),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: here((station) => _CodaStar(station: station))),
        SizedBox(height: compact ? 0 : 8),
        SizedBox(
          height: _CodaFace.station(context),
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: PageView.builder(
              key: ObjectKey(controller),
              controller: controller,
              pageSnapping: false,
              physics: const _DialPhysics(),
              itemCount: _loops ? null : _dial.length,
              itemBuilder: (context, page) => _CodaStation(
                key: ValueKey(page),
                station: _stationAt(page),
                offset: () => page - _position,
                motion: controller,
                semantics: (child) => _semantics(context, page, child),
                onTap: (current) => _play(_stationAt(page), current: current),
                onLongPress: (face) => _menu(face, _stationAt(page)),
              ),
            ),
          ),
        ),
        SizedBox(height: gap),
        here(
          (station) => _CodaTools(
            station: station,
            onMenu: (button) => _menu(button, station),
          ),
        ),
        SizedBox(height: gap),
        _Dial(
          controller: controller,
          position: () => _position,
          size: width,
          onTurnBy: _turnBy,
          height: _CodaFace.dial(compact),
          label: (page) {
            if (!_loops && (page < 0 || page >= _dial.length)) return null;
            final name = _stationAt(page).name;
            return radioFrequencyOf(name)?.number ?? name;
          },
        ),
        SizedBox(height: gap),
        here(
          (station) => _CodaTransport(
            station: station,
            onPlay: (current) => _play(station, current: current),
            onTurnBy: _turnBy,
          ),
        ),
        SizedBox(height: compact ? 0 : 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36),
          child: PlayerVolumeControl(
            foreground: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    );
  }
}

/// Saves the station at the needle; filled once it is among the listener's.
class _CodaStar extends ConsumerWidget {
  const _CodaStar({required this.station});

  final RadioStation station;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final saved = ref.watch(
      radioProvider.select((state) => state.isFavorite(station.id)),
    );
    return AppIconButton(
      key: ValueKey('radio-tuner-heart:${station.id}'),
      tooltip: saved ? l10n.radioRemoveFavorite : l10n.radioAddFavorite,
      isSelected: saved,
      color: Theme.of(context).colorScheme.primary,
      iconSize: 32,
      icon: const Icon(CupertinoIcons.star),
      selectedIcon: const Icon(CupertinoIcons.star_fill),
      selectedSwap: GlyphSwapKind.love,
      onPressed: () => toggleRadioFavorite(context, ref, station),
    );
  }
}

/// One station on the face. It moves a little with the dial and gives way
/// to the next one.
class _CodaStation extends ConsumerWidget {
  const _CodaStation({
    super.key,
    required this.station,
    required this.offset,
    required this.motion,
    required this.semantics,
    required this.onTap,
    required this.onLongPress,
  });

  final RadioStation station;

  /// How many stations it stands past the needle.
  final double Function() offset;
  final Listenable motion;
  final Widget Function(Widget child) semantics;
  final void Function(bool current) onTap;
  final void Function(BuildContext face) onLongPress;

  /// The part of a page's own way that the face moves.
  static const _drift = 0.25;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final paper = context.isPaper;
    final compact = _CodaFace.compact(context);
    final playback = ref.watch(radioStationPlaybackProvider(station.id));
    final onAir = playback.isCurrent
        ? ref.watch(radioOnAirTitleProvider)
        : null;
    final connecting = playback.isCurrent && playback.isLoading
        ? l10n.playerLiveConnecting
        : null;
    final details = radioStationDetails(context, station);
    final frequency = radioFrequencyOf(station.name);
    final (first, second) = frequency == null
        ? (details, connecting ?? onAir ?? '')
        : (
            radioNameWithout(station.name, frequency),
            connecting ?? onAir ?? details,
          );
    final ink = colors.onSurface.withValues(alpha: paper ? 1 : 0.75);
    final family = DefaultTextStyle.of(context).style.fontFamily;
    final thin = TextStyle(
      color: ink,
      height: 1,
      letterSpacing: -1,
      // Hairlines break up on an e-ink screen.
      fontWeight: paper ? FontWeight.w400 : FontWeight.w200,
      // The bundled Inter starts at the regular weight. An iPhone's own font
      // and most a listener picks have thin cuts of their own.
      fontFamily: !paper && family == 'Inter' ? 'Inter Thin' : null,
      fontFamilyFallback: !paper && family == 'Inter' ? const ['Inter'] : null,
    );
    TextStyle line(double size, FontWeight weight) =>
        TextStyle(color: ink, fontSize: size, height: 1.25, fontWeight: weight);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final width = MediaQuery.sizeOf(context).width;
    final figures = frequency == null
        ? _CodaName(station.name, style: thin, compact: compact)
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              frequency.number,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: thin.copyWith(
                fontSize: compact ? 84 : 112,
                letterSpacing: -2,
              ),
            ),
          );
    final face = Builder(
      builder: (face) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(playback.isCurrent),
        onLongPress: () => onLongPress(face),
        child: semantics(figures),
      ),
    );
    return _DialFollower(
      motion: motion,
      pose: () {
        final offset = this.offset();
        return (
          opacity: (1 - 2 * offset.abs()).clamp(0.0, 1.0),
          scale: 1,
          dx: (rtl ? 1 : -1) * offset * width * (1 - _drift),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          children: [
            SizedBox(
              height: _CodaFace.display(compact),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(child: face),
                  // Beside the figures, over the band.
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AudioOutputButton(color: colors.primary),
                      if (frequency != null)
                        ExcludeSemantics(
                          child: Text(
                            frequency.band,
                            textScaler: TextScaler.noScaling,
                            style: line(24, FontWeight.w300),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            ExcludeSemantics(
              child: SizedBox(
                height: _CodaFace.lines(context),
                child: Column(
                  children: [
                    Expanded(
                      flex: 5,
                      child: _CodaLine(
                        first,
                        style: line(
                          frequency == null
                              ? _CodaFace.lineSize
                              : _CodaFace.nameSize,
                          paper ? FontWeight.w500 : FontWeight.w300,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: _CodaLine(
                        second,
                        style: line(_CodaFace.lineSize, FontWeight.w400),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CodaLine extends StatelessWidget {
  const _CodaLine(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: style,
    ),
  );
}

/// A station's name as large as its room allows, on two lines if it must.
class _CodaName extends StatelessWidget {
  const _CodaName(this.name, {required this.style, required this.compact});

  final String name;
  final TextStyle style;
  final bool compact;

  /// The sizes it tries with the lines each may take.
  static const _sizes = [(64.0, 1), (52.0, 1), (42.0, 2), (34.0, 2)];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final direction = Directionality.of(context);
      final base = DefaultTextStyle.of(context).style.merge(style);
      TextStyle at(double size) => style.copyWith(fontSize: size, height: 1.1);
      var chosen = (28.0, compact ? 2 : 3);
      for (final (size, lines) in _sizes) {
        if (compact && size > 52) continue;
        final painter = TextPainter(
          text: TextSpan(text: name, style: base.merge(at(size))),
          textDirection: direction,
          maxLines: lines,
        )..layout(maxWidth: constraints.maxWidth);
        // A name of one long word would break in its middle.
        final word = painter.minIntrinsicWidth;
        final fits =
            !painter.didExceedMaxLines &&
            word <= constraints.maxWidth &&
            painter.height <= constraints.maxHeight;
        painter.dispose();
        if (fits) {
          chosen = (size, lines);
          break;
        }
      }
      return Center(
        widthFactor: 1,
        child: Text(
          name,
          maxLines: chosen.$2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          // As wide as its words, so the output button stands beside them.
          textWidthBasis: TextWidthBasis.longestLine,
          textScaler: TextScaler.noScaling,
          style: at(chosen.$1),
        ),
      );
    },
  );
}

/// The menu, the saved stations and Share.
class _CodaTools extends StatelessWidget {
  const _CodaTools({required this.station, required this.onMenu});

  final RadioStation station;
  final void Function(BuildContext button) onMenu;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final color = Theme.of(context).colorScheme.primary;
    return CodaPlacedRow(
      height: 48,
      centers: const [0.225, 0.5, 0.775],
      children: [
        Builder(
          builder: (button) => IconButton(
            key: const ValueKey('radio-tuner-menu'),
            tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
            color: color,
            icon: const _CodaToolMark(_CodaTool.more),
            onPressed: () => onMenu(button),
          ),
        ),
        IconButton(
          key: const ValueKey('radio-tuner-saved'),
          tooltip: l10n.radioYourStations,
          color: color,
          icon: const _CodaToolMark(_CodaTool.saved),
          onPressed: () =>
              pushPage<void>(context, (_) => const RadioSavedScreen()),
        ),
        Builder(
          builder: (button) => IconButton(
            key: const ValueKey('radio-tuner-share'),
            tooltip: l10n.radioShareStation,
            color: color,
            icon: const Icon(CupertinoIcons.share, size: 27),
            onPressed: () => shareRadioStation(
              station,
              contextMenuOriginOf(button) ?? Offset.zero,
            ),
          ),
        ),
      ],
    );
  }
}

enum _CodaTool { more, saved }

/// The three open rings of the menu and the lines with stars, which the
/// icon font does not have.
class _CodaToolMark extends StatelessWidget {
  const _CodaToolMark(this.tool);

  final _CodaTool tool;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(34, 27),
    painter: _CodaToolPainter(
      tool,
      IconTheme.of(context).color ?? Theme.of(context).colorScheme.primary,
      context.isPaper ? 2 : 1.4,
    ),
  );
}

class _CodaToolPainter extends CustomPainter {
  const _CodaToolPainter(this.tool, this.color, this.stroke);

  final _CodaTool tool;
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final middle = size.center(Offset.zero);
    switch (tool) {
      case _CodaTool.more:
        for (final step in const [-11.0, 0.0, 11.0]) {
          canvas.drawCircle(middle.translate(step, 0), 3.7, line);
        }
      case _CodaTool.saved:
        final fill = Paint()..color = color;
        for (final step in const [-9.5, 0.0, 9.5]) {
          final y = middle.dy + step;
          canvas.drawPath(_star(Offset(3.6, y), 3.6), fill);
          canvas.drawLine(Offset(11, y), Offset(size.width, y), line);
        }
    }
  }

  static Path _star(Offset center, double radius) => Path()
    ..addPolygon([
      for (var point = 0; point < 10; point++)
        center +
            Offset.fromDirection(
              -math.pi / 2 + point * math.pi / 5,
              point.isEven ? radius : radius * 0.42,
            ),
    ], true);

  @override
  bool shouldRepaint(_CodaToolPainter oldDelegate) =>
      oldDelegate.tool != tool ||
      oldDelegate.color != color ||
      oldDelegate.stroke != stroke;
}

/// The station before, play and the station after.
class _CodaTransport extends ConsumerWidget {
  const _CodaTransport({
    required this.station,
    required this.onPlay,
    required this.onTurnBy,
  });

  final RadioStation station;
  final void Function(bool current) onPlay;
  final ValueChanged<int> onTurnBy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final playback = ref.watch(radioStationPlaybackProvider(station.id));
    final playing = playback.isCurrent && playback.isPlaying;
    final ink = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: context.isPaper ? 1 : 0.9);
    // Media controls keep their order in right-to-left languages.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: CodaPlacedRow(
        height: 56,
        centers: const [0.27, 0.5, 0.73],
        children: [
          MornyePlaybackButton(
            key: const ValueKey('radio-tuner-previous'),
            icon: CupertinoIcons.backward_fill,
            color: ink,
            iconSize: 32,
            padding: const EdgeInsets.all(8),
            tooltip: l10n.playerPreviousStation,
            onPressed: () => onTurnBy(-1),
          ),
          MornyePlaybackButton(
            key: const ValueKey('radio-tuner-play'),
            icon: playing
                ? CupertinoIcons.pause_fill
                : CupertinoIcons.play_fill,
            color: ink,
            iconSize: playing ? 40 : 36,
            padding: EdgeInsets.all(playing ? 8 : 10),
            tooltip: playing ? l10n.actionPause : l10n.tooltipPlay,
            loading: playback.isCurrent && playback.isLoading,
            onPressed: () => onPlay(playback.isCurrent),
          ),
          MornyePlaybackButton(
            key: const ValueKey('radio-tuner-next'),
            icon: CupertinoIcons.forward_fill,
            color: ink,
            iconSize: 32,
            padding: const EdgeInsets.all(8),
            tooltip: l10n.playerNextStation,
            onPressed: () => onTurnBy(1),
          ),
        ],
      ),
    );
  }
}

/// The dial: a scale between two lines, each station's figures or name over
/// its long line, and the needle that stands still.
class _CodaDialPainter extends CustomPainter {
  _CodaDialPainter({
    required this.motion,
    required this.position,
    required this.label,
    required this.rtl,
    required this.line,
    required this.ink,
    required this.needle,
    required this.font,
  }) : super(repaint: motion);

  final Listenable motion;
  final double Function() position;
  final String? Function(int page) label;
  final bool rtl;
  final Color line;
  final Color ink;
  final Color needle;
  final TextStyle font;

  static const _ticks = 10;
  static const _tickStep = 9.6;
  static const stationStep = _ticks * _tickStep;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.width / 2;
    final turned = position();
    final reach = middle / stationStep + 1;
    final edge = Paint()
      ..color = line
      ..strokeWidth = 1.5;
    canvas
      ..drawLine(const Offset(0, .75), Offset(size.width, .75), edge)
      ..drawLine(
        Offset(0, size.height - .75),
        Offset(size.width, size.height - .75),
        edge,
      )
      ..save()
      ..clipRect(Offset.zero & size);
    final top = size.height * .5;
    final tick = Paint()
      ..color = ink
      ..strokeWidth = 1;
    double along(double station) =>
        middle + (rtl ? -1 : 1) * (station - turned) * stationStep;
    for (
      var page = (turned - reach).floor();
      page <= (turned + reach).ceil();
      page++
    ) {
      final name = label(page);
      if (name == null) continue;
      for (var index = 0; index < _ticks; index++) {
        // From half a step before the station to half a step after it.
        final x = along(page + (index - _ticks / 2) / _ticks);
        final height = switch (index) {
          0 => 14.0,
          _ when index == _ticks ~/ 2 => 23.0,
          _ => 8.0,
        };
        canvas.drawLine(Offset(x, top), Offset(x, top + height), tick);
      }
      final center = along(page.toDouble());
      // The station at the needle has its name in large over the dial.
      final clear = ((center - middle).abs() / (stationStep * .6)).clamp(
        0.0,
        1.0,
      );
      if (clear == 0) continue;
      final text = TextPainter(
        text: TextSpan(
          text: name,
          style: font.merge(
            TextStyle(
              color: ink.withValues(alpha: ink.a * clear * clear),
              fontSize: 13,
              height: 1.2,
            ),
          ),
        ),
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        maxLines: 1,
        ellipsis: '\u2026',
      )..layout(maxWidth: stationStep - 10);
      text
        ..paint(canvas, Offset(center - text.width / 2, top - 22))
        ..dispose();
    }
    canvas
      ..restore()
      ..drawRect(
        Rect.fromLTRB(middle - 2, 0, middle + 2, size.height),
        Paint()..color = needle,
      );
  }

  @override
  bool shouldRepaint(_CodaDialPainter oldDelegate) => true;
}

/// The face without a station, while the stations load.
class _CodaFaceSkeleton extends StatelessWidget {
  const _CodaFaceSkeleton();

  @override
  Widget build(BuildContext context) {
    final compact = _CodaFace.compact(context);
    final gap = compact ? 6.0 : 14.0;
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        SizedBox(
          height:
              48 + (compact ? 0 : 8) + _CodaFace.station(context) + gap + 48,
          child: const Center(child: AppLoadingIndicator(size: 32)),
        ),
        SizedBox(height: gap),
        CustomPaint(
          size: Size(double.infinity, _CodaFace.dial(compact)),
          painter: _CodaDialPainter(
            motion: const AlwaysStoppedAnimation(0),
            position: () => 0,
            label: (_) => '',
            rtl: false,
            line: colors.outlineVariant,
            ink: colors.onSurfaceVariant,
            needle: colors.primary,
            font: DefaultTextStyle.of(context).style,
          ),
        ),
        SizedBox(height: gap + 56 + (compact ? 0 : 6) + 48),
      ],
    );
  }
}
