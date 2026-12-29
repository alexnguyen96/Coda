part of 'coda_player_layout.dart';

/// What stands on [_CodaStage].
enum _StagePart {
  panel,
  header,
  names,
  clocks,
  transport,
  volume,
  artwork,
  coverBar,
  scrubber,
  arrow,
  minimize,
}

/// The portrait player and its lyrics or queue, as the two ends of one
/// movement. The panel lies behind the artwork: opening it draws the artwork
/// into its corner while the seek line and the controls glide down, and
/// closing it plays the same backwards. A finger on the arrow over the line
/// holds the movement wherever it is.
///
/// Each part is laid out once and only moves, so a held slider or a playing
/// cover goes through it unbroken.
class _CodaStage extends StatefulWidget {
  const _CodaStage({
    required this.player,
    required this.room,
    required this.needed,
    required this.coverSize,
    required this.volume,
  });

  final CodaPlayerLayout player;
  final Size room;

  /// The height of the names and controls under the artwork.
  final double needed;
  final double coverSize;
  final bool volume;

  @override
  State<_CodaStage> createState() => _CodaStageState();
}

class _CodaStageState extends State<_CodaStage> with TickerProviderStateMixin {
  /// 0 with only the player on the page, 1 with only the panel.
  late final AnimationController _open;

  /// How far an animated cover has grown over the whole stage.
  late final AnimationController _fill;

  /// How much of the panel's controls shows: idle lyrics put them away.
  late final AnimationController _controls;

  /// The panel on its way out keeps what it showed.
  Widget? _panel;
  bool _lowVolume = false;
  late ({bool player, bool panel}) _shown;

  /// Where the finger took the arrow, how open the panel was then, and how
  /// open the finger has it now.
  ({double y, double open, double now})? _drag;

  bool get _panelOpen => widget.player.page != 0;
  bool get _controlsHidden =>
      widget.player.page == 1 && widget.player.controlsHidden;

  @override
  void initState() {
    super.initState();
    _open = AnimationController(vsync: this, value: _panelOpen ? 1 : 0)
      ..addListener(_onOpen);
    _fill = AnimationController(
      vsync: this,
      value: widget.player.coverFills ? 1 : 0,
    );
    _controls = AnimationController(
      vsync: this,
      value: _controlsHidden ? 0 : 1,
    );
    _shown = _showing;
  }

  @override
  void didUpdateWidget(_CodaStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.player;
    if ((old.page != 0) != _panelOpen) {
      _drag = null;
      _run(_open, _panelOpen);
    }
    if (old.coverFills != widget.player.coverFills) {
      _run(_fill, widget.player.coverFills);
    }
    if ((old.page == 1 && old.controlsHidden) != _controlsHidden) {
      _run(_controls, !_controlsHidden);
    }
  }

  @override
  void dispose() {
    _open.dispose();
    _fill.dispose();
    _controls.dispose();
    super.dispose();
  }

  ({bool player, bool panel}) get _showing => (
    player: !_panelOpen || _open.value < 1,
    panel: _panelOpen || _open.value > 0,
  );

  void _onOpen() {
    if (_showing != _shown) setState(() {});
  }

  void _run(AnimationController controller, bool to) {
    final motion = PlayerLyricsControlsCollapse.motionOf(context);
    controller.animateTo(
      to ? 1 : 0,
      duration: motion.duration,
      curve: motion.curve,
    );
  }

  double _localY(Offset global) =>
      (context.findRenderObject()! as RenderBox).globalToLocal(global).dy;

  void _startDrag(DragStartDetails details) {
    _open.stop();
    _drag = (
      y: _localY(details.globalPosition),
      open: _open.value,
      now: _open.value,
    );
  }

  /// The player is back once the finger is at the artwork's lower edge.
  void _moveDrag(DragUpdateDetails details, double band) {
    final drag = _drag;
    if (drag == null) return;
    final travel = math.max(1.0, drag.y - band);
    final now = (drag.open * (_localY(details.globalPosition) - band) / travel)
        .clamp(0.0, 1.0);
    _drag = (y: drag.y, open: drag.open, now: now);
    // E-ink cannot keep up with a finger; it changes once, on release.
    if (!context.isPaper) _open.value = now;
  }

  void _endDrag([double velocity = 0]) {
    final drag = _drag;
    _drag = null;
    if (drag == null) return;
    if (velocity < -300 || velocity <= 300 && drag.now < 0.7) {
      widget.player.onPageChanged(0);
    } else {
      _run(_open, true);
    }
  }

  /// The panel's things come in between [from] and [to] of the way; the
  /// player's leave there.
  Animation<double> _within(double from, double to, {bool leaving = false}) {
    final part = _open.drive(CurveTween(curve: Interval(from, to)));
    return leaving ? part.drive(Tween(begin: 1, end: 0)) : part;
  }

  /// Controls the lyrics put away stay mounted but hold still.
  Widget _awayWithLyrics(Widget child) => IgnorePointer(
    ignoring: _controlsHidden,
    child: ExcludeSemantics(
      excluding: _controlsHidden,
      child: FadeTransition(
        opacity: _controls,
        child: TickerMode(enabled: !_controlsHidden, child: child),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final room = widget.room;
    _shown = _showing;
    if (_panelOpen) {
      _panel = player._panelContent(context);
    } else if (!_shown.panel) {
      _panel = null;
    }
    // The room grows as the lyrics put the controls away; whether it takes
    // the volume stays as it was with them.
    if (!_controlsHidden && _controls.value == 1) {
      _lowVolume = widget.volume && room.height >= 540;
    }
    // Too low for the artwork over the controls: the player scrolls.
    final height = math.max(room.height, widget.needed + 140);
    final band = math.min(room.width, height - widget.needed);
    // Nearly square, the artwork fills the band and loses a sliver. A lower
    // band shows all of it in the middle.
    final fills = band >= room.width * 0.8 && widget.coverSize >= 1;
    final side = math.max(0.0, band * math.min(1.0, widget.coverSize));
    final live = mediaKindOf(player.mediaItem).isLive;
    final controls = !player.coverFills;
    Widget part(_StagePart id, Widget child) => LayoutId(id: id, child: child);
    final stage = CustomMultiChildLayout(
      delegate: _StageLayout(
        open: _open,
        fill: _fill,
        controls: _controls,
        band: band,
        cover: fills
            ? Rect.fromLTWH(0, 0, room.width, band)
            : Rect.fromLTWH(
                (room.width - side) / 2,
                (band - side) / 2,
                side,
                side,
              ),
        lowVolume: _lowVolume,
        direction: Directionality.of(context),
      ),
      children: [
        if (_shown.panel) ...[
          part(
            _StagePart.panel,
            FadeTransition(
              opacity: _within(0.05, 0.6),
              child: ClipRect(
                clipper: _PanelClip(_open, band - _StageLayout.header),
                child: IgnorePointer(
                  ignoring: !_panelOpen,
                  child: RepaintBoundary(
                    child: Column(
                      children: [
                        const _Hairline(),
                        Expanded(child: _panel ?? const SizedBox.shrink()),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          part(
            _StagePart.header,
            IgnorePointer(
              ignoring: !_panelOpen,
              child: FadeTransition(
                opacity: _within(0.55, 1),
                child: _CompactHeader(player: player),
              ),
            ),
          ),
        ],
        if (controls) ...[
          if (_shown.player)
            part(
              _StagePart.names,
              IgnorePointer(
                ignoring: _panelOpen,
                child: FadeTransition(
                  opacity: _within(0, 0.35, leaving: true),
                  child: _Names(
                    player: player,
                    grow: math
                        .min(room.width / 320, (height - band) / 200)
                        .clamp(1.0, 1.25),
                  ),
                ),
              ),
            ),
          part(_StagePart.clocks, _awayWithLyrics(player._clocks())),
          part(_StagePart.transport, _awayWithLyrics(player._transport())),
          if (widget.volume && (_lowVolume || _shown.player))
            part(
              _StagePart.volume,
              _awayWithLyrics(
                FadeTransition(
                  opacity: _lowVolume
                      ? kAlwaysCompleteAnimation
                      : _within(0, 0.35, leaving: true),
                  child: PlayerVolumeControl(
                    foreground: player.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
        ],
        part(
          _StagePart.artwork,
          Stack(
            fit: StackFit.expand,
            children: [
              if (_shown.panel)
                KeyedSubtree(
                  key: const ValueKey('compact'),
                  child: player._compactArtwork(context),
                ),
              if (_shown.player)
                FadeTransition(
                  key: const ValueKey('expanded'),
                  // A moving cover becomes the still one at the end.
                  opacity: _within(0.75, 1, leaving: true),
                  child: player._expandedArtwork(context),
                ),
            ],
          ),
        ),
        if (player.coverFills) part(_StagePart.coverBar, player.coverBar),
        if (controls) ...[
          if (!live)
            part(_StagePart.scrubber, _awayWithLyrics(player._scrubber())),
          if (_shown.panel)
            part(
              _StagePart.arrow,
              _awayWithLyrics(
                IgnorePointer(
                  ignoring: !_panelOpen,
                  child: FadeTransition(
                    opacity: _within(0.4, 0.9),
                    child: _PanelArrow(
                      color: player.colorScheme.onSurface,
                      onTap: () => player.onPageChanged(0),
                      onDragStart: _startDrag,
                      onDragUpdate: (details) => _moveDrag(details, band),
                      onDragEnd: (details) =>
                          _endDrag(details.primaryVelocity ?? 0),
                      onDragCancel: _endDrag,
                    ),
                  ),
                ),
              ),
            ),
          if (_shown.player)
            part(
              _StagePart.minimize,
              IgnorePointer(
                ignoring: _panelOpen,
                child: FadeTransition(
                  opacity: _within(0, 0.25, leaving: true),
                  child: _MinimizeButton(
                    onPressed: player.onMinimize,
                    overArtwork: fills,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
    return SingleChildScrollView(
      primary: false,
      physics: height > room.height && !_panelOpen
          ? null
          : const NeverScrollableScrollPhysics(),
      child: AnimatedBuilder(
        animation: Listenable.merge([_open, _controls]),
        child: stage,
        builder: (context, child) => SizedBox(
          width: room.width,
          height: lerpDouble(height, room.height, _open.value),
          child: ClipRect(
            // Only while the controls fold: an opening player moves them
            // through this box's edges.
            clipBehavior: _controls.value < 1 ? Clip.hardEdge : Clip.none,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Stands every part between its place on the player and its place over or
/// under the panel.
class _StageLayout extends MultiChildLayoutDelegate {
  _StageLayout({
    required this.open,
    required this.fill,
    required this.controls,
    required this.band,
    required this.cover,
    required this.lowVolume,
    required this.direction,
  }) : super(relayout: Listenable.merge([open, fill, controls]));

  /// The small cover and the names beside it, over the panel.
  static const header = 64.0;

  /// From the panel's lower edge to the seek line, where the arrow is.
  static const _arrowBand = 30.0;

  /// A finger takes the arrow a little into the panel too.
  static const _arrowSize = Size(120, 44);

  final Animation<double> open;
  final Animation<double> fill;
  final Animation<double> controls;

  /// The seek line's place on the player, at the artwork's lower edge.
  final double band;
  final Rect cover;
  final bool lowVolume;
  final TextDirection direction;

  @override
  void performLayout(Size size) {
    final t = open.value;
    final wide = BoxConstraints.tightFor(width: size.width);
    double height(_StagePart id, [BoxConstraints? constraints]) =>
        hasChild(id) ? layoutChild(id, constraints ?? wide).height : 0;
    void place(_StagePart id, double left, double closed, [double? opened]) {
      if (!hasChild(id)) return;
      positionChild(id, Offset(left, lerpDouble(closed, opened ?? closed, t)!));
    }

    final names = height(
      _StagePart.names,
      BoxConstraints.tightFor(width: math.max(0, size.width - 48)),
    );
    final clocks = height(_StagePart.clocks);
    final transport = height(_StagePart.transport);
    final volume = height(_StagePart.volume);

    // The player's rows share the spare height under the clocks.
    final rowsTop = band + CodaScrubber.barHeight + clocks;
    final gap =
        math.max(0.0, size.height - rowsTop - names - transport - volume) /
        (volume > 0 ? 4 : 3);
    final transportTop = rowsTop + gap + names + gap;

    // The panel's stack up from the foot, and sink into it when put away.
    final low =
        _arrowBand +
        CodaScrubber.barHeight +
        clocks +
        transport +
        (lowVolume ? volume : 0);
    final foot = size.height - low * controls.value;
    final line = foot + _arrowBand;
    final lowTransport = line + CodaScrubber.barHeight + clocks;

    place(_StagePart.names, 24, rowsTop + gap);
    place(
      _StagePart.clocks,
      0,
      band + CodaScrubber.barHeight,
      line + CodaScrubber.barHeight,
    );
    place(_StagePart.transport, 0, transportTop, lowTransport);
    place(
      _StagePart.volume,
      0,
      transportTop + transport + gap,
      lowTransport + transport,
    );

    height(
      _StagePart.panel,
      BoxConstraints.tightFor(
        width: size.width,
        height: math.max(0, foot - header),
      ),
    );
    place(_StagePart.panel, 0, header);
    height(_StagePart.header, wide.tighten(height: header));
    place(_StagePart.header, 0, 0);

    const small = 48.0;
    final corner = Rect.fromLTWH(
      direction == TextDirection.ltr
          ? CodaTheme.pageInset
          : size.width - CodaTheme.pageInset - small,
      (header - small) / 2,
      small,
      small,
    );
    final large = Rect.lerp(cover, Offset.zero & size, fill.value)!;
    final artwork = Rect.lerp(large, corner, t)!;
    layoutChild(_StagePart.artwork, BoxConstraints.tight(artwork.size));
    positionChild(_StagePart.artwork, artwork.topLeft);
    height(_StagePart.coverBar, BoxConstraints.tight(size));
    place(_StagePart.coverBar, 0, 0);

    height(_StagePart.scrubber, wide.tighten(height: CodaScrubber.height));
    const half = CodaScrubber.height / 2;
    place(_StagePart.scrubber, 0, band - half, line - half);
    height(_StagePart.arrow, BoxConstraints.tight(_arrowSize));
    place(
      _StagePart.arrow,
      (size.width - _arrowSize.width) / 2,
      band - _arrowSize.height,
      line - _arrowSize.height,
    );
    if (hasChild(_StagePart.minimize)) {
      final button = layoutChild(_StagePart.minimize, const BoxConstraints());
      place(
        _StagePart.minimize,
        direction == TextDirection.ltr ? 0 : size.width - button.width,
        0,
      );
    }
  }

  @override
  bool shouldRelayout(_StageLayout old) =>
      band != old.band ||
      cover != old.cover ||
      lowVolume != old.lowVolume ||
      direction != old.direction ||
      open != old.open ||
      fill != old.fill ||
      controls != old.controls;
}

/// Shows the panel down to the seek line while that is on its way.
class _PanelClip extends CustomClipper<Rect> {
  _PanelClip(this.open, this.closed) : super(reclip: open);

  final Animation<double> open;

  /// The panel's height over the line on the player.
  final double closed;

  @override
  Rect getClip(Size size) =>
      Offset.zero &
      Size(
        size.width,
        math.max(0, lerpDouble(closed, size.height, open.value)!),
      );

  @override
  bool shouldReclip(_PanelClip old) => closed != old.closed || open != old.open;
}

/// The arrow over the seek line of an open panel. A tap brings the player
/// back; a finger can draw it up instead.
class _PanelArrow extends StatelessWidget {
  const _PanelArrow({
    required this.color,
    required this.onTap,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });

  final Color color;
  final VoidCallback onTap;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final GestureDragCancelCallback? onDragCancel;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.nowPlayingBackToPlayer,
    child: GestureDetector(
      key: const ValueKey('coda-player-arrow'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onVerticalDragStart: onDragStart,
      onVerticalDragUpdate: onDragUpdate,
      onVerticalDragEnd: onDragEnd,
      onVerticalDragCancel: onDragCancel,
      child: Align(
        alignment: const Alignment(0, 0.45),
        child: Icon(
          CupertinoIcons.chevron_compact_up,
          size: 26,
          color: color.withValues(alpha: context.isPaper ? 1 : 0.5),
        ),
      ),
    ),
  );
}
