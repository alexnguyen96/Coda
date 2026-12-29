import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:intl/intl.dart' show Bidi;
import 'package:mornye/services/cover_files.dart';
import 'package:mornye/services/outside/notice_pictures.dart';
import 'package:mornye/theme/cover_palette.dart';
import 'package:mornye/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _log = AppLogger('PlaylistCoverArt');

/// The ground where no song has a cover to take one from: the pink of Apple's
/// own mixes.
const playlistCoverPink = Color(0xffec4281);

/// How many pixels a drawn cover has on a side.
const _side = 720.0;

/// Draws a cover for a playlist without one, as Apple has them for its mixes:
/// [name] in white on the color of [art], the cover of the first song. Gives
/// a file to be moved or deleted, or null when [art] cannot be read now.
Future<File?> drawPlaylistCover(String name, String? art) async {
  // The system lets no app draw that is out of sight.
  if (const {
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  }.contains(WidgetsBinding.instance.lifecycleState)) {
    return null;
  }
  try {
    var ground = playlistCoverPink;
    if (art != null && art.isNotEmpty) {
      final file = await coverFileOf(coverUriOf(art));
      if (file == null) return null;
      ground = await _groundOf(file) ?? ground;
    }
    final png = await drawOutsidePng(
      const Size.square(_side),
      1,
      (canvas) => paintPlaylistCover(canvas, _side, name, ground),
    );
    final folder = await getTemporaryDirectory();
    final file = File(
      p.join(
        folder.path,
        'playlist_cover_${DateTime.now().microsecondsSinceEpoch}.png',
      ),
    );
    return await file.writeAsBytes(png);
  } on Object catch (error) {
    _log.w('Could not draw a cover: ${error.runtimeType}');
    return null;
  }
}

Future<Color?> _groundOf(File cover) async {
  const side = 64;
  final (:image, average: _) = await decodeCover(cover, side);
  try {
    final pixels = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    return pixels == null ? null : playlistCoverGround(pixels, side);
  } finally {
    image.dispose();
  }
}

/// The color a playlist takes from a cover of [side] times [side] straight
/// RGBA [pixels]: the one the cover stands on when its edge has one, else the
/// one it reads as. Dark enough for white letters, and never quite black.
Color? playlistCoverGround(ByteData pixels, int side) {
  final edge = _edgeColor(pixels, side);
  final reads = coverSourceColor(pixels);
  // A white or a gray ground says nothing about the cover.
  final color = edge == null || (_isGray(edge) && edge.r > 0.4)
      ? reads ?? edge
      : edge;
  if (color == null) return null;
  var ground = HSLColor.fromColor(color.withValues(alpha: 1));
  final saturation = ground.saturation;
  ground = ground
      .withLightness(math.max(ground.lightness, 0.12))
      // A mean is duller than the cover it comes from; gray stays gray.
      .withSaturation(
        saturation < 0.08
            ? saturation
            : math.max(saturation, math.min(saturation * 1.4, 0.7)),
      );
  // Yellow and green are brighter than blue at the same lightness.
  while (ground.toColor().computeLuminance() > _brightest) {
    ground = ground.withLightness(ground.lightness - 0.01);
  }
  return ground.toColor();
}

/// White has a contrast of 3.4 on it, as on [playlistCoverPink]: enough for
/// large bold letters.
const _brightest = 0.26;

bool _isGray(Color color) =>
    math.max(color.r, math.max(color.g, color.b)) -
        math.min(color.r, math.min(color.g, color.b)) <
    0.07;

/// The color most of the outermost pixels have, or null when they differ as
/// in a photo.
Color? _edgeColor(ByteData pixels, int side) {
  const rim = 3;
  final edge = <(int, int, int)>[
    for (var y = 0; y < side; y++)
      for (var x = 0; x < side; x++)
        if (x < rim || y < rim || x >= side - rim || y >= side - rim)
          if ((y * side + x) * 4 case final at
              when pixels.getUint8(at + 3) > 200)
            (
              pixels.getUint8(at),
              pixels.getUint8(at + 1),
              pixels.getUint8(at + 2),
            ),
  ];
  if (edge.isEmpty) return null;
  final bins = <int, int>{};
  for (final (r, g, b) in edge) {
    final bin = (r >> 5) << 6 | (g >> 5) << 3 | b >> 5;
    bins[bin] = (bins[bin] ?? 0) + 1;
  }
  final most = bins.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  (double, double, double) center = (
    (most >> 6) * 32 + 16.0,
    (most >> 3 & 7) * 32 + 16.0,
    (most & 7) * 32 + 16.0,
  );
  var share = 0.0;
  // The bin only says where to look; its neighbors belong to the color too.
  for (var turn = 0; turn < 3; turn++) {
    var red = 0, green = 0, blue = 0, count = 0;
    for (final (r, g, b) in edge) {
      final (cr, cg, cb) = center;
      if ((r - cr).abs() > 28 || (g - cg).abs() > 28 || (b - cb).abs() > 28) {
        continue;
      }
      red += r;
      green += g;
      blue += b;
      count++;
    }
    if (count == 0) return null;
    center = (red / count, green / count, blue / count);
    share = count / edge.length;
  }
  if (share < 0.55) return null;
  final (r, g, b) = center;
  return Color.fromARGB(255, r.round(), g.round(), b.round());
}

/// Paints [name] on [ground] in a square of [side]: a thin line, then the
/// words in bold from the top left. A long name takes smaller letters, and
/// one that is still too long ends in "…".
void paintPlaylistCover(Canvas canvas, double side, String name, Color ground) {
  const white = Color(0xffffffff);
  final left = side * 0.082;
  final width = side - 2 * left;
  canvas
    ..drawRect(Offset.zero & Size.square(side), Paint()..color = ground)
    ..drawRect(
      Rect.fromLTWH(left, side * 0.084, width, side * 0.006),
      Paint()..color = white.withValues(alpha: 0.5),
    );
  final text = name.trim().replaceAll(RegExp(r'\s+'), ' ');
  final rightToLeft = Bidi.detectRtlDirectionality(text);
  TextPainter lay(double size, int lines) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: white,
        fontFamily: Platform.isIOS || Platform.isMacOS
            ? 'CupertinoSystemDisplay'
            : 'Inter',
        fontSize: side * size,
        fontWeight: FontWeight.w700,
        letterSpacing: side * size * -0.015,
        height: 1.1,
      ),
    ),
    textDirection: rightToLeft ? TextDirection.rtl : TextDirection.ltr,
    maxLines: lines,
    ellipsis: '…',
  )..layout(minWidth: width, maxWidth: width);

  TextPainter? fits, holds, last;
  final tried = <TextPainter>[];
  for (final (size, lines) in const [(0.14, 4), (0.122, 5), (0.106, 5)]) {
    tried.add(last = lay(size, lines));
    if (last.didExceedMaxLines) continue;
    holds ??= last;
    // No word is cut where smaller letters keep it whole.
    if (last.minIntrinsicWidth <= width) {
      fits = last;
      break;
    }
  }
  (fits ?? holds ?? last!).paint(canvas, Offset(left, side * 0.166));
  for (final painter in tried) {
    painter.dispose();
  }
}
