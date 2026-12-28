import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:mornye/services/cover_cache_manager.dart';

/// How wide the pictures of a feed are for their height. Feeds hand over
/// addresses alone, so the shape is read off an address that names it, else
/// off the picture once it is there.
abstract final class CoverShape {
  static const _most = 512;
  static final _ratios = <String, double>{};

  static final _named = RegExp(r'(?:^|[/_=\-.])w?(\d{2,4})(?:x|-h)(\d{2,4})');

  /// The width over the height the address of a picture gives, if it does.
  static double? named(String url) {
    // The last pair is the size served; earlier ones may be the original's.
    final match = _named.allMatches(url).lastOrNull;
    if (match == null) return null;
    final width = int.parse(match[1]!);
    final height = int.parse(match[2]!);
    return height < 16 || width < 16 ? null : width / height;
  }

  /// What is known of the picture at [url] without reading it.
  static double? peek(String? url) =>
      url == null || url.isEmpty ? null : _ratios[url] ?? named(url);

  static void _keep(String url, double ratio) {
    if (_ratios.length >= _most) _ratios.remove(_ratios.keys.first);
    _ratios[url] = ratio;
  }

  /// Whether a picture this much wider than tall is a banner, not a cover.
  static bool isWide(double? ratio) => ratio != null && ratio >= 1.25;
}

/// Builds with the shape of the picture at [url] once it is known; null until
/// then.
class CoverShapeBuilder extends StatefulWidget {
  const CoverShapeBuilder({
    super.key,
    required this.url,
    required this.builder,
  });

  final String? url;
  final Widget Function(BuildContext context, double? ratio) builder;

  @override
  State<CoverShapeBuilder> createState() => _CoverShapeBuilderState();
}

class _CoverShapeBuilderState extends State<CoverShapeBuilder> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_onImage, onError: (_, _) {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _read();
  }

  @override
  void didUpdateWidget(CoverShapeBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _read();
  }

  void _read() {
    _stream?.removeListener(_listener);
    _stream = null;
    final url = widget.url;
    if (url == null || !url.startsWith('http')) return;
    if (CoverShape.peek(url) != null) return;
    // Small, for its proportions alone.
    _stream = ResizeImage(
      CachedNetworkImageProvider(url, cacheManager: CoverCacheManager.instance),
      width: 64,
    ).resolve(createLocalImageConfiguration(context))..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool sync) {
    final ratio = info.image.width / info.image.height;
    info.dispose();
    CoverShape._keep(widget.url!, ratio);
    _stream?.removeListener(_listener);
    _stream = null;
    if (!mounted) return;
    // A picture in memory answers while this builds.
    sync ? (context as Element).markNeedsBuild() : setState(() {});
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, CoverShape.peek(widget.url));
}
