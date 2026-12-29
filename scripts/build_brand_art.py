#!/usr/bin/env python3
"""Draw Coda's icon and write every picture made from it.

A pair of notes in white on the colors of iOS 9's first Apple Music, the icon
of Nona by the same author. The notes are repeated by hand where a platform
draws them itself: lib/widgets/motion/brand_mark.dart and
ios/PlayerWidget/CoverPlayerView.swift. This script writes the Android vectors.

Usage: python3 scripts/build_brand_art.py   (needs Pillow and NumPy)
"""

import json
import math
import re
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android/app/src/main/res"
XCASSETS = ROOT / "ios/Runner/Assets.xcassets"

# The notes on a square of 1000, in three parts that overlap on their stems so
# that the splash screen can move them: the beam and both heads.
BEAM = "M359,229 L731,149 V560 H695 V316 L388,378 V560 H359 Z"
LEFT = ("M388,430 V745 C388,803 350,838 283,838 C229,838 192,808 192,763 "
        "C192,714 232,680 291,670 C330,663 359,655 359,622 V430 Z")
RIGHT = ("M731,430 V672 C731,729 693,765 626,765 C572,765 535,735 535,690 "
         "C535,641 575,607 634,597 C672,590 695,581 695,549 V430 Z")
NOTES = (BEAM, LEFT, RIGHT)
NOTES_BOX = (192, 149, 731, 838)

# The app draws the mark in a box of 38 by 50 at (31, 23) of a 100 unit
# square; the notes stand in its middle.
BOX = (31.0, 23.0, 38.0, 50.0)
UNIT = BOX[2] / (NOTES_BOX[2] - NOTES_BOX[0])

# The ground, from the top left to the bottom right.
GROUND = (
    ("C94DEB", "EA509E", "FF6552", "FF6B4A"),
    ("A752F2", "CB5BA9", "E57562", "DC7E72"),
    ("5A78FD", "4C9DEE", "50C2CC", "7CC3BD"),
    ("3A96FB", "27B9EE", "2BE0DA", "45DCCB"),
)

WHITE = (255, 255, 255)
PINK = (255, 45, 85)

# Icon ids with their tile and mark, as in lib/models/app_icon_variant.dart.
TILES = {
    "Teal": ("1E4E4F", "BBEBEC"),
    "Green": ("304E33", "C8EBC8"),
    "Purple": ("4B4263", "E9DDFF"),
    "Blue": ("324963", "D1E4FF"),
    "Red": ("673B36", "FFDAD5"),
    "Orange": ("61401E", "FFDCBE"),
    "Pink": ("643B48", "FFD8E2"),
    "Ink": ("121616", "BBEBEC"),
    "White": ("FFFFFF", "1E4E4F"),
}


def rgb(value):
    return tuple(int(value[i : i + 2], 16) for i in (0, 2, 4))


def outline(path):
    """The corners of [path], its curves as many short lines."""
    points = []
    for name, text in re.findall(r"([MLHVCZ])([^MLHVCZ]*)", path):
        n = [float(t) for t in re.findall(r"-?[\d.]+", text)]
        if name == "V":
            points.append((points[-1][0], n[0]))
        elif name == "H":
            points.append((n[0], points[-1][1]))
        elif name == "C":
            points = flat([points[-1], tuple(n)], points[:-1])
        elif n:
            points.append(tuple(n))
    return points


def flat(path, before=()):
    """[path], whose curves are tuples of six numbers, as corners."""
    points = [*before, path[0]]
    for part in path[1:]:
        if len(part) == 2:
            points.append(part)
            continue
        x0, y0 = points[-1]
        x1, y1, x2, y2, x3, y3 = part
        for step in range(1, 33):
            t = step / 32
            u = 1 - t
            points.append((
                u**3 * x0 + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t**3 * x3,
                u**3 * y0 + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t**3 * y3))
    return points


def notes(size, scale=1.0, center=None):
    """How much of each pixel the notes cover, their square [scale] of [size]
    wide. [center] puts the middle of the notes themselves there."""
    k = 4 if size < 2000 else 1
    mask = Image.new("L", (round(size) * k,) * 2, 0)
    draw = ImageDraw.Draw(mask)
    side = size * k * scale
    if center:
        ox = center[0] * k - (NOTES_BOX[0] + NOTES_BOX[2]) / 2000 * side
        oy = center[1] * k - (NOTES_BOX[1] + NOTES_BOX[3]) / 2000 * side
    else:
        ox = oy = (size * k - side) / 2
    for part in NOTES:
        draw.polygon([(ox + x / 1000 * side, oy + y / 1000 * side)
                      for x, y in outline(part)], fill=255)
    return mask if k == 1 else mask.resize((round(size),) * 2, Image.LANCZOS)


def ground(size, scale=1.0):
    """The colors of [GROUND] over [scale] of the square, without a seam."""
    def weights(t):
        # Catmull and Rom's spline through four points.
        k = np.minimum((t * 3).astype(int), 2)
        f = t * 3 - k
        out = np.zeros((len(t), 4))
        for step, part in enumerate((
                (-f**3 + 2 * f**2 - f) / 2, (3 * f**3 - 5 * f**2 + 2) / 2,
                (-3 * f**3 + 4 * f**2 + f) / 2, (f**3 - f**2) / 2)):
            np.add.at(out, (np.arange(len(t)), np.clip(k + step - 1, 0, 3)), part)
        return out

    at = weights(np.clip(.5 + ((np.arange(size) + .5) / size - .5) / scale, 0, 1))
    grid = np.array([[rgb(color) for color in row] for row in GROUND], float)
    pixels = np.einsum("yi,xj,ijc->yxc", at, at, grid)
    return Image.fromarray(np.clip(pixels, 0, 255).round().astype(np.uint8), "RGB")


def icon(size, back=None, front=WHITE):
    """The square icon. None takes the colors of the ground."""
    under = ground(size) if back is None else Image.new("RGB", (size, size), back)
    over = ground(size) if front is None else Image.new("RGB", (size, size), front)
    under.paste(over, (0, 0), notes(size))
    return under


def clear(size, height, color):
    """The notes alone, [height] tall in the middle of a clear canvas."""
    side = max(size)
    square = notes(side, height / (NOTES_BOX[3] - NOTES_BOX[1]) * 1000 / side,
                   (side / 2, side / 2))
    mask = square.crop(((side - size[0]) // 2, (side - size[1]) // 2,
                        (side - size[0]) // 2 + size[0], (side - size[1]) // 2 + size[1]))
    image = Image.new("RGBA", size, (*color, 255))
    image.putalpha(mask)
    return image


def cut(face, size, radius):
    """[face] with round corners in the middle of a clear square."""
    shape = Image.new("L", (face.width * 4, face.height * 4), 0)
    ImageDraw.Draw(shape).rounded_rectangle(
        [0, 0, shape.width - 1, shape.height - 1], radius * 4, fill=255)
    face = face.convert("RGBA")
    face.putalpha(shape.resize(face.size, Image.LANCZOS))
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    at = (size - face.width) // 2
    canvas.alpha_composite(face, (at, at))
    return canvas


# The holiday icon: a 512 unit drawing, the same as the Android drawables.
FLAKES = [(92, 112, 9, .9), (70, 236, 6, .55), (110, 336, 8, .8), (424, 300, 9, .9),
          (446, 190, 6, .55), (140, 64, 6, .5), (404, 84, 7, .7)]
BACK = [(-128, 478), (-90, 478, -40, 463, 0, 446), (80, 412, 150, 406, 236, 424),
        (330, 444, 410, 404, 512, 410), (560, 412.8, 600, 420, 640, 424)]
FRONT = [(-128, 462), (-90, 462, -40, 454.7, 0, 440), (60, 418, 124, 420, 176, 434),
         (206, 442, 218, 414, 256, 412), (294, 410, 308, 440, 344, 430),
         (380, 420, 462, 432, 512, 448), (552, 460.8, 600, 468, 640, 468)]
HAT = [(-50, 0), (-50, -58, -22, -104, 22, -104), (64, -104, 92, -70, 98, -24),
       (70, -10), (50, 0)]
HAT_AT = (290, 163)
HAT_TURN = -12
# The side of the notes' square, as a part of the 512 units.
HOLIDAY_NOTES = 0.79
FOLD = [(24, -60), (50, -58, 66, -42, 71, -18), (52, -8), (50, -32, 42, -48, 24, -60)]


def holiday(size, back="1E4E4F", front="BBEBEC", far=("BBEBEC", .38), near="FFFFFF"):
    """The notes in a Santa hat, standing in snow. None as [back] or [front]
    takes the colors of the ground; [far] and [near] are the two banks."""
    k = 4

    def fill(color):
        return (ground(512 * k) if color is None
                else Image.new("RGB", (512 * k, 512 * k), rgb(color)))

    under = fill(back)
    canvas = under.copy()

    def layer(shape, color, alpha=1.0):
        mask = Image.new("L", canvas.size, 0)
        shape(ImageDraw.Draw(mask), round(255 * alpha))
        canvas.paste(Image.new("RGB", canvas.size, color), (0, 0), mask)

    def disc(x, y, r):
        return lambda d, a: d.ellipse(
            [(x - r) * k, (y - r) * k, (x + r) * k, (y + r) * k], fill=a)

    def bank(path):
        points = [(x * k, y * k) for x, y in flat(path)]
        return lambda d, a: d.polygon(
            [*points, (640 * k, 640 * k), (-128 * k, 640 * k)], fill=a)

    for x, y, r, alpha in FLAKES:
        layer(disc(x, y, r), WHITE, alpha)
    layer(bank(BACK), rgb(far[0]), far[1])
    canvas.paste(fill(front), (0, 0), notes(512 * k, HOLIDAY_NOTES, (256 * k, 296 * k)))

    turn = math.radians(HAT_TURN)

    def place(x, y):
        x, y = x * .86, y * .86
        return ((HAT_AT[0] + x * math.cos(turn) - y * math.sin(turn)) * k,
                (HAT_AT[1] + x * math.sin(turn) + y * math.cos(turn)) * k)

    def shape(points):
        return [place(x, y) for x, y in points]

    def ring(cx, cy, r):
        return [(cx + r * math.cos(a / 24 * math.pi), cy + r * math.sin(a / 24 * math.pi))
                for a in range(48)]

    brim = ring(-44, 0, 20)[12:37] + ring(44, 0, 20)[36:] + ring(44, 0, 20)[:13]
    puff = ring(86, -8, 22)
    # A gap in the background color parts the hat from the mark.
    gap = round(16 * .86 * k)
    for outline in (flat(HAT), brim, puff):
        points = shape(outline)
        around = Image.new("L", canvas.size, 0)
        draw = ImageDraw.Draw(around)
        draw.line([*points, points[0], points[1]], fill=255, width=gap, joint="curve")
        draw.polygon(points, fill=255)
        canvas.paste(under, (0, 0), around)
    for points, color in ((flat(HAT), "E2493F"), (flat(FOLD), "B8322B"),
                          (brim, "FFFFFF"), (puff, "FFFFFF")):
        layer(lambda d, a, p=shape(points): d.polygon(p, fill=a), rgb(color))
    layer(bank(FRONT), rgb(near))
    return canvas.resize((size, size), Image.LANCZOS)


# The colors of an iPhone's dark icon and of the one it tints itself.
DARK = "141416"
TINTED = ("000000", "E6E6E6")


def season(size, look="light"):
    """What Adaptive shows at Christmas: Coda's own icon in the snow."""
    if look == "dark":
        return holiday(size, DARK, None, ("FFFFFF", .16), "C9CDD6")
    if look == "tinted":
        return holiday(size, *TINTED, ("FFFFFF", .2), "8A8A8A")
    return holiday(size, None, "FFFFFF", ("FFFFFF", .4), "E3EEFF")


def halves(light, dark):
    """[light] over [dark], parted from the top right to the bottom left."""
    k = 4
    mask = Image.new("L", (light.width * k, light.height * k), 0)
    ImageDraw.Draw(mask).polygon([(0, 0), (mask.width, 0), (0, mask.height)], fill=255)
    return Image.composite(light, dark, mask.resize(light.size, Image.LANCZOS))


def icon_set(name, default, dark=None, tinted=None):
    """An iPhone icon to pick. One without a [dark] look keeps its own in dark
    mode too, where iOS would else darken it."""
    folder = XCASSETS / f"AppIcon{name}.appiconset"
    file = f"AppIcon{name}.png"
    save(default, folder / file)
    images = [(None, file), ("dark", file)]
    for look, image in (("dark", dark), ("tinted", tinted)):
        if image is None:
            continue
        file = f"AppIcon{name}-{look}.png"
        save(image, folder / file)
        images = [entry for entry in images if entry[0] != look] + [(look, file)]
    entries = []
    for look, file in images:
        entry = {"filename": file, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        if look:
            entry = {"appearances": [{"appearance": "luminosity", "value": look}], **entry}
        entries.append(entry)
    text = json.dumps({"images": entries, "info": {"author": "xcode", "version": 1}},
                      indent=2, separators=(",", " : "))
    (folder / "Contents.json").write_text(text + "\n", encoding="utf-8")


def save(image, path):
    path = ROOT / path
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True)


def wordmark(size, ink):
    """The notes and the name side by side, on a clear [size] canvas."""
    width, height = size
    k = 4
    canvas = Image.new("RGBA", (width * k, height * k), (*ink, 0))
    face = ImageFont.truetype(str(ROOT / "assets/fonts/InterVariable.ttf"),
                              round(height * .92 * k))
    face.set_variation_by_name("SemiBold")
    draw = ImageDraw.Draw(canvas)
    left, top, right, bottom = draw.textbbox((0, 0), "Coda", font=face)
    side = round(height * k * BOX[2] / BOX[3])
    gap = height * .16 * k
    start = round((canvas.width - side - gap - (right - left)) / 2)
    canvas.alpha_composite(clear((side, height * k), height * k * .96, ink), (start, 0))
    draw.text((start + side + gap - left, (canvas.height - bottom - top) / 2),
              "Coda", font=face, fill=(*ink, 255))
    return canvas.resize(size, Image.LANCZOS)


def vector(path, size, view, body, note="Written by scripts/build_brand_art.py."):
    (RES / path).write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<!-- {note} -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="{size}dp"
    android:height="{size}dp"
    android:viewportWidth="{view}"
    android:viewportHeight="{view}">
{body}</vector>
""", encoding="utf-8")


def group(scale, x, y, color, names=()):
    """The notes in a group, each part named for an animation."""
    parts = ""
    for part, name in zip(NOTES, names or ("", "", "")):
        pad = " " * (12 if name else 8)
        path = (f'{pad}<path\n{pad}    android:fillColor="{color}"\n'
                f'{pad}    android:pathData="{part}" />\n')
        parts += f'        <group android:name="{name}">\n{path}        </group>\n' if name else path
    return (f'    <group\n        android:scaleX="{scale:g}"\n        android:scaleY="{scale:g}"\n'
            f'        android:translateX="{x:g}"\n        android:translateY="{y:g}">\n'
            f"{parts}    </group>\n")


def middle(view, scale, x=None, y=None):
    """Where a group goes for the middle of the notes to be at x and y."""
    x = view / 2 if x is None else x
    y = view / 2 if y is None else y
    return (round(x - (NOTES_BOX[0] + NOTES_BOX[2]) / 2 * scale, 3),
            round(y - (NOTES_BOX[1] + NOTES_BOX[3]) / 2 * scale, 3))


def beat():
    """The notes of the splash screen, moved by the beat of the app's own
    opening (lib/widgets/opening/opening_beat.dart)."""
    source = (ROOT / "lib/widgets/opening/opening_beat.dart").read_text(encoding="utf-8")
    targets = ""
    for name in ("left", "right", "stem"):
        table = re.search(rf"static const {name} = \[(.*?)\];", source, re.S)[1]
        frames = ""
        for time, reach in re.findall(r"\(([\d.]+), (-?[\d.]+)\)", table):
            # Up by half of the reach, in the units of the notes.
            move = -float(reach) * .5 / UNIT + 0.0
            frames += f"""                    <keyframe
                        android:fraction="{round(float(time) / 1.8, 5):g}"
                        android:interpolator="@android:interpolator/accelerate_decelerate"
                        android:value="{round(move, 2):g}"
                        android:valueType="floatType" />
"""
        targets += f"""    <target android:name="{name}">
        <aapt:attr name="android:animation">
            <objectAnimator
                android:duration="1800"
                android:interpolator="@android:interpolator/linear"
                android:repeatCount="infinite">
                <propertyValuesHolder android:propertyName="translateY">
{frames}                </propertyValuesHolder>
            </objectAnimator>
        </aapt:attr>
    </target>
"""
    (RES / "drawable/opening_mark_playing.xml").write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<!-- The mark while the app loads: its notes play. The same beat as
     lib/widgets/opening/opening_beat.dart, which goes on with it. Written by
     scripts/build_brand_art.py. -->
<animated-vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:drawable="@drawable/opening_mark">
{targets}</animated-vector>
""", encoding="utf-8")


def android():
    save(ground(216, 2 / 3), RES / "drawable-nodpi/ic_launcher_background.png")
    # The launcher shows the middle two thirds of the 108 dp.
    vector("drawable/ic_launcher_monochrome.xml", 108, 1000,
           group(2 / 3, 500 / 3, 500 / 3, "#FFFFFF"))
    # The dark icon's notes, in the colors of the ground.
    front = ground(432, 2 / 3).convert("RGBA")
    front.putalpha(notes(432, 2 / 3))
    save(front, RES / "drawable-nodpi/app_icon_dark_foreground.png")
    # Pictures, for the other icons tint them.
    for density, size in (("mdpi", 108), ("hdpi", 162), ("xhdpi", 216),
                          ("xxhdpi", 324), ("xxxhdpi", 432)):
        front = Image.new("RGBA", (size, size), (*WHITE, 255))
        front.putalpha(notes(size, 2 / 3))
        save(front, RES / f"drawable-{density}/ic_launcher_foreground.png")
    for density, size in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                          ("xxhdpi", 144), ("xxxhdpi", 192)):
        save(icon(size), RES / f"mipmap-{density}/ic_launcher.png")
    save(wordmark((703, 200), WHITE), RES / "drawable-nodpi/tv_wordmark.png")

    # A status bar icon fills its square but for a small margin.
    scale = 22 / 24 * 24 / (NOTES_BOX[3] - NOTES_BOX[1])
    vector("drawable/ic_notification_mornye.xml", 24, 24,
           group(round(scale, 5), *middle(24, scale), "#FFFFFF"))
    scale = 1.92 * UNIT
    vector("drawable/opening_mark.xml", 288, 288,
           group(round(scale, 5), *middle(288, scale), "?attr/openingMark",
                 ("stem", "left", "right")),
           "The mark, 96 dp high in the middle of a splash screen icon. Each part has a "
           "name\n     for opening_mark_playing to move. Written by scripts/build_brand_art.py.")
    beat()

    path = RES / "drawable/app_icon_holiday_foreground.xml"
    text = path.read_text(encoding="utf-8")
    scale = 512 * HOLIDAY_NOTES / 1000
    x, y = middle(512, scale, 256, 296)
    body = group(round(scale, 5), x, y, "#BBEBEC").replace("\n    ", "\n        ")
    text = re.sub(r"(<group\s+android:translateX=\"128\"\s+android:translateY=\"128\">\n)"
                  r".*?(        <group\s+android:rotation)",
                  lambda m: m[1] + "    " + body.rstrip(" ") + m[2], text, count=1, flags=re.S)
    for name, value in (("rotation", HAT_TURN), ("translateX", HAT_AT[0]), ("translateY", HAT_AT[1])):
        text = re.sub(rf'(android:rotation=.*?|)(android:{name}=")[^"]*"',
                      lambda m, v=value: (m[1] or "") + m[2] + f'{v}"' if name == "rotation" or m[1]
                      else m[0], text, flags=re.S)
    path.write_text(text, encoding="utf-8")


def main():
    save(icon(1024), "assets/images/logo.png")
    save(icon(256), "assets/images/app_icon_coda.png")
    save(clear((608, 800), 775, WHITE), "assets/images/logo-transparent.png")
    save(holiday(256), "assets/images/app_icon_holiday.png")
    save(icon(256, rgb(DARK), None), "assets/images/app_icon_dark.png")
    save(halves(icon(256), icon(256, rgb(DARK), None)), "assets/images/app_icon_adaptive.png")
    for name, color in (("white", WHITE), ("black", (0, 0, 0))):
        save(wordmark((703, 200), color), f"assets/brand/coda/coda-lockup-{name}.png")
    save(cut(icon(512), 512, 512 * .22), "assets/brand/coda/coda-badge.png")
    android()

    primary = XCASSETS / "AppIcon.appiconset"
    # For an iPhone whose icons are light, dark or tinted.
    light, dark = icon(1024), icon(1024, rgb(DARK), None)
    tinted = icon(1024, *map(rgb, TINTED))
    save(light, primary / "light.png")
    save(dark, primary / "dark.png")
    save(tinted, primary / "tinted.png")
    # The same once more: iOS does not always go back to the primary icon.
    icon_set("Adaptive", light, dark, tinted)
    icon_set("Light", light, tinted=tinted)
    icon_set("Dark", dark, tinted=tinted)
    icon_set("Season", season(1024), season(1024, "dark"), season(1024, "tinted"))
    for name, (back, front) in TILES.items():
        icon_set(name, icon(1024, rgb(back), rgb(front)))
    icon_set("Holiday", holiday(1024))
    for name, size in (("", 120), ("@2x", 240), ("@3x", 360)):
        save(clear((size, size), size * .8, PINK),
             XCASSETS / f"LaunchImage.imageset/LaunchImage{name}.png")

    mac = ROOT / "macos/Runner/Assets.xcassets"
    # Apple's grid puts a tile of 824 in the middle of 1024.
    large = cut(icon(824), 1024, 185)
    for size in (16, 32, 64, 128, 256, 512, 1024):
        save(large.resize((size, size), Image.LANCZOS),
             mac / f"AppIcon.appiconset/app_icon_{size}.png")
    save(cut(holiday(412), 512, 92), mac / "HolidayIcon.imageset/HolidayIcon.png")
    for size in (128, 256):
        save(cut(icon(size), size, size * .22), f"linux/packaging/icons/coda-{size}.png")
    resources = ROOT / "windows/runner/resources"
    cut(icon(256), 256, 56).save(resources / "app_icon.ico", sizes=[(256, 256)])
    cut(holiday(256), 256, 56).save(resources / "holiday_icon.ico", sizes=[(256, 256)])


if __name__ == "__main__":
    main()
