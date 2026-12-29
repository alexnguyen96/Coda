part of 'coda_collection_header.dart';

/// The shapes of the moving covers seen so far, by their addresses. They come
/// taller than wide or square, which only the video itself tells.
class _MovingShapes extends ChangeNotifier {
  static final seen = _MovingShapes();

  static const _most = 128;

  /// Apple Music's covers for a phone, until the video says otherwise.
  static const _usual = 3 / 4;

  final _ratios = <String, double>{};

  double of(String video) => _ratios[video] ?? _usual;

  void learn(String video, double ratio) {
    if (!ratio.isFinite || ratio <= 0) return;
    final shape = ratio.clamp(0.6, 1.8);
    if ((of(video) - shape).abs() < 0.005) return;
    if (_ratios.length >= _most) _ratios.remove(_ratios.keys.first);
    _ratios[video] = shape;
    notifyListeners();
  }
}

/// Where a moving cover and the name on it stand, from the top of the page
/// under the bar.
@immutable
class _MovingPlace {
  const _MovingPlace({
    required this.picture,
    required this.name,
    required this.under,
  });

  factory _MovingPlace.of(BuildContext context, double ratio) {
    final screen = MediaQuery.sizeOf(context);
    final under = MediaQuery.paddingOf(context).top + CodaTheme.navBarHeight;
    // From side to side on a phone. A tablet and a phone on its side would
    // have nothing but the cover on the screen.
    final whole = screen.width / ratio;
    final height = screen.width >= 600 || screen.width > screen.height * 0.8
        ? math.min(whole, math.max(240.0, screen.height * 0.62))
        : whole;
    final picture = Size(math.min(screen.width, height * ratio), height);
    // A tall cover has its foot under the name, a square one next to nothing.
    final name = math.max(
      height * 0.74,
      math.min(picture.width, height) * 0.92,
    );
    return _MovingPlace(picture: picture, name: name - under, under: under);
  }

  final Size picture;

  /// The top of the name.
  final double name;

  /// How much of the picture lies under the status bar and the bar.
  final double under;

  /// The bottom of the picture.
  double get end => picture.height - under;

  @override
  bool operator ==(Object other) =>
      other is _MovingPlace &&
      other.picture == picture &&
      other.name == name &&
      other.under == under;

  @override
  int get hashCode => Object.hash(picture, name, under);
}

class _MovingPlaceTween extends Tween<_MovingPlace> {
  _MovingPlaceTween({super.begin, super.end});

  @override
  _MovingPlace lerp(double t) => _MovingPlace(
    picture: Size.lerp(begin!.picture, end!.picture, t)!,
    name: begin!.name + (end!.name - begin!.name) * t,
    under: begin!.under + (end!.under - begin!.under) * t,
  );
}

/// Builds with the place of the cover that [video] has, or with null where
/// covers stand still: without one, on paper, and with motion turned off.
class _MovingBuilder extends ConsumerStatefulWidget {
  const _MovingBuilder({required this.video, required this.builder});

  final String? video;

  /// [late] is whether the page was there before its video was known.
  final Widget Function(BuildContext context, _MovingPlace? place, bool late)
  builder;

  @override
  ConsumerState<_MovingBuilder> createState() => _MovingBuilderState();
}

class _MovingBuilderState extends ConsumerState<_MovingBuilder> {
  /// What the first build found.
  late final bool _late;

  @override
  void initState() {
    super.initState();
    _late = widget.video == null;
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    if (video == null ||
        context.isPaper ||
        MediaQuery.disableAnimationsOf(context) ||
        !ref.watch(settingsProvider.select((s) => s.motionArtworkEnabled))) {
      return widget.builder(context, null, _late);
    }
    return ListenableBuilder(
      listenable: _MovingShapes.seen,
      builder: (context, _) => widget.builder(
        context,
        _MovingPlace.of(context, _MovingShapes.seen.of(video)),
        _late,
      ),
    );
  }
}

/// The top of a page whose cover moves: all of the cover, from side to side
/// and from the top of the screen, that goes into the page's own color at its
/// foot. The name, the artist and the buttons begin there.
class _MovingTop extends _CollectionParts {
  const _MovingTop({
    required this.place,
    required this.late,
    required this.video,
    required super.header,
    super.more,
  });

  final _MovingPlace place;

  /// Whether the page showed its still cover before, which gives way.
  final bool late;
  final String video;

  @override
  Widget build(BuildContext context) => SliverLayoutInfoBuilder<bool>(
    select: (constraints) => constraints.scrollOffset < place.end,
    builder: (context, seen) => SliverToBoxAdapter(
      child: TweenAnimationBuilder(
        tween: _MovingPlaceTween(
          // From where the still cover's page had the name.
          begin: late
              ? _MovingPlace(
                  picture: place.picture,
                  name: 8,
                  under: place.under,
                )
              : place,
          end: place,
        ),
        duration: _turn,
        curve: Curves.easeInOutCubic,
        builder: (context, place, _) => _stack(context, place, seen: seen),
      ),
    ),
  );

  static const _turn = Duration(milliseconds: 420);

  Widget _stack(
    BuildContext context,
    _MovingPlace place, {
    required bool seen,
  }) => Stack(
    clipBehavior: Clip.none,
    children: [
      Positioned(
        left: 0,
        right: 0,
        top: -place.under,
        height: place.picture.height,
        child: _Pulled(
          // A cover that has scrolled away rests.
          child: TickerMode(
            enabled: seen,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: late ? 0 : 1, end: 1),
              duration: _turn,
              builder: (context, shown, child) =>
                  Opacity(opacity: shown, child: child),
              child: _MovingPicture(place: place, video: video, header: header),
            ),
          ),
        ),
      ),
      // The cover itself takes the taps over the name.
      Padding(
        padding: EdgeInsets.only(top: place.name),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, place.end - place.name),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [_foot(context), _line(context)],
          ),
        ),
      ),
    ],
  );

  Widget _foot(BuildContext context) => Padding(
    // The round button has 6 of its own around it.
    padding: const EdgeInsetsDirectional.fromSTEB(
      CodaTheme.pageInset - 6,
      0,
      6,
      4,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            6,
            0,
            CodaTheme.pageInset - 6,
            6,
          ),
          child: _details(context, size: 25),
        ),
        if (header.actions != null)
          Row(
            children: [
              _placed(context, CodaPlace.cover),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _placed(context, CodaPlace.icons),
                ),
              ),
            ],
          ),
      ],
    ),
  );
}

/// The cover, still until its video is there, and its way into the page.
class _MovingPicture extends StatelessWidget {
  const _MovingPicture({
    required this.place,
    required this.video,
    required this.header,
  });

  final _MovingPlace place;
  final String video;
  final AlbumDetailHeader header;

  @override
  Widget build(BuildContext context) {
    final page =
        CodaTint.of(context) ?? Theme.of(context).scaffoldBackgroundColor;
    final Size(:width, :height) = place.picture;
    final narrow = width < MediaQuery.widthOf(context) - 1;
    final fallback = switch (header.background) {
      MotionHeaderBanner(:final fallback) => fallback,
      final picture => picture,
    };
    // A still cover is square. It fades out over what a tall one has more.
    final side = math.min(width, height);
    Widget cover = Stack(
      fit: StackFit.expand,
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: SizedBox.square(
            dimension: side,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0.8, 1],
                colors: [Colors.white, Color(0x00ffffff)],
              ).createShader(bounds),
              child: header.coverBuilder?.call(context, side) ?? fallback,
            ),
          ),
        ),
        // The still cover under it keeps what a tap and a long press do.
        IgnorePointer(
          child: MotionHeaderBanner(
            key: ValueKey(video),
            videoUrl: video,
            fallback: const SizedBox.expand(),
            onAspectRatioChanged: (ratio) =>
                _MovingShapes.seen.learn(video, ratio),
          ),
        ),
      ],
    );
    if (narrow) {
      cover = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          stops: [0, 0.05, 0.95, 1],
          colors: [
            Color(0x00ffffff),
            Colors.white,
            Colors.white,
            Color(0x00ffffff),
          ],
        ).createShader(bounds),
        child: cover,
      );
    }
    final name = ((place.name + place.under) / height).clamp(0.0, 0.94);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (narrow) CodaCoverMist(source: header.paletteSource),
        Center(
          child: SizedBox(width: width, height: height, child: cover),
        ),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [
                  0,
                  0.2,
                  0.2,
                  name * 0.74,
                  name,
                  name + (1 - name) * 0.4,
                  1,
                ],
                colors: [
                  // The clock and the bar's buttons stand on this.
                  const Color(0x59000000),
                  const Color(0x00000000),
                  page.withValues(alpha: 0),
                  page.withValues(alpha: 0),
                  page.withValues(alpha: 0.7),
                  page.withValues(alpha: 0.9),
                  page,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Grows with a page that is pulled down, so nothing opens over it.
class _Pulled extends StatelessWidget {
  const _Pulled({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) return child;
    return AnimatedBuilder(
      animation: position,
      child: child,
      builder: (context, child) {
        final pull = position.hasPixels ? math.max(0.0, -position.pixels) : 0.0;
        return LayoutBuilder(
          builder: (context, box) => Transform.scale(
            scale: 1 + pull / box.maxHeight,
            alignment: Alignment.bottomCenter,
            child: child,
          ),
        );
      },
    );
  }
}
