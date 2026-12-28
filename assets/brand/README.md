# Coda's icon

White notes on the colors of iOS 9's first Apple Music: the icon of
[Nona](https://github.com/alexnguyen96/Nona), by the same author.

`python3 scripts/build_brand_art.py` draws it for every platform, together with
the notes in other colors, the holiday icon, the splash screens and the
wordmark. It needs Pillow and NumPy. Two places repeat the outline by hand:
`lib/widgets/motion/brand_mark.dart` and `ios/PlayerWidget/CoverPlayerView.swift`.

`logo/` holds the brand kit of Mornye, for naming the app Coda is made from.
