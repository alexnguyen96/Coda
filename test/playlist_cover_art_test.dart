import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/services/outside/notice_pictures.dart';
import 'package:mornye/services/playlist_cover_art.dart';

const _side = 64;

/// A cover of [ground] with a square of [middle] in it.
ByteData _cover(Color Function(int x, int y) ground, [Color? middle]) {
  final pixels = ByteData(_side * _side * 4);
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      final inside = x > 15 && x < 48 && y > 15 && y < 48;
      final color = inside ? middle ?? ground(x, y) : ground(x, y);
      pixels.setUint32(
        (y * _side + x) * 4,
        color.toARGB32() << 8 & 0xffffff00 | 0xff,
      );
    }
  }
  return pixels;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  group('the color', () {
    HSLColor ground(ByteData pixels) =>
        HSLColor.fromColor(playlistCoverGround(pixels, _side)!);

    test('is the one the cover stands on', () {
      const blue = Color(0xff2060c0);
      final color = ground(_cover((_, _) => blue, const Color(0xffe03020)));
      expect(color.hue, closeTo(HSLColor.fromColor(blue).hue, 3));
    });

    test('is the one in the middle where the cover stands on white', () {
      const green = Color(0xff209040);
      final color = ground(_cover((_, _) => const Color(0xfffcfcfc), green));
      expect(color.hue, closeTo(HSLColor.fromColor(green).hue, 3));
    });

    test('is the one it reads as where the edge has many', () {
      const red = Color(0xffc02030);
      final color = ground(
        _cover((x, y) => Color(0xff000000 | (x * 4) * 0x010101), red),
      );
      expect(color.hue, closeTo(HSLColor.fromColor(red).hue, 8));
    });

    test('lets white letters be read, and is never quite black', () {
      for (final color in const [
        Color(0xffffffff),
        Color(0xffffff40),
        Color(0xffffc0d0),
        Color(0xff80ff80),
        Color(0xff000000),
      ]) {
        final made = playlistCoverGround(_cover((_, _) => color), _side)!;
        expect(made.computeLuminance(), inInclusiveRange(0.005, 0.27));
      }
      // Gray stays gray.
      expect(ground(_cover((_, _) => const Color(0xff808080))).saturation, 0);
      expect(playlistCoverGround(ByteData(_side * _side * 4), _side), isNull);
    });
  });

  group('the picture', () {
    const size = 200;
    const ground = Color(0xff104080);

    Future<Uint8List> paint(String name) async => drawOutsidePng(
      const Size.square(size * 1.0),
      1,
      (canvas) => paintPlaylistCover(canvas, size * 1.0, name, ground),
      format: ui.ImageByteFormat.rawRgba,
    );

    /// The rows of pixels with letters on them, below the line.
    List<int> lines(Uint8List pixels) => [
      for (var y = 25; y < size; y++)
        if ([
          for (var x = 0; x < size; x++) pixels[(y * size + x) * 4],
        ].any((red) => red > 0x60))
          y,
    ];

    test('has the name at the top left', () async {
      final rows = lines(await paint('Road'));
      expect(rows.first, lessThan(size * 0.25));
      expect(rows.last, lessThan(size * 0.35));
      expect(lines(await paint('')), isEmpty);
    });

    test('ends a name that is too long before the bottom', () async {
      final some = lines(await paint('Songs of ours'));
      final many = lines(await paint(List.filled(80, 'Songs').join(' ')));
      expect(many.last, greaterThan(some.last));
      expect(many.last, lessThan(size * 0.9));
      final word = lines(await paint('Songs' * 80));
      expect(word.last, lessThan(size * 0.9));
    });
  });

  group('a file', () {
    late Directory folder;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('coda_cover_art');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder.path,
      );
    });
    tearDown(() => folder.delete(recursive: true));

    Future<Color> corner(File file) async {
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final image = (await codec.getNextFrame()).image;
      expect((image.width, image.height), (720, 720));
      final pixels = (await image.toByteData())!;
      image.dispose();
      codec.dispose();
      return Color.fromARGB(
        255,
        pixels.getUint8(0),
        pixels.getUint8(1),
        pixels.getUint8(2),
      );
    }

    test('is pink without a song to take the color from', () async {
      expect(
        await corner((await drawPlaylistCover('Road', null))!),
        playlistCoverPink,
      );
    });

    test('has the color of the first song', () async {
      final art = File('${folder.path}/art.png');
      await art.writeAsBytes(
        await drawOutsidePng(
          const Size.square(100),
          1,
          (canvas) => canvas.drawColor(const Color(0xff2060c0), BlendMode.src),
        ),
      );
      final color = await corner((await drawPlaylistCover('Road', art.path))!);
      expect(HSLColor.fromColor(color).hue, closeTo(216, 3));
    });

    test('waits while the song or the screen is not there', () async {
      expect(await drawPlaylistCover('Road', '${folder.path}/no.png'), isNull);
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(await drawPlaylistCover('Road', null), isNull);
    });
  });
}
