import 'package:material_ui/material_ui.dart';

const String kThemeModeKey = 'theme_mode';
const String kUseDynamicColorKey = 'use_dynamic_color';
const String kSeedColorKey = 'seed_color';
const String kUseAmoledKey = 'use_amoled';
const String kSoftLightBackgroundKey = 'soft_light_background';
const String kThemeStyleKey = 'theme_style';
const String kMornyeAccentKey = 'mornye_accent';
const String kMornyeAccentMovedToBlueKey = 'mornye_accent_moved_to_blue';
const String kUseSystemFontKey = 'use_system_font';
const String kCustomFontIdKey = 'custom_font_id';
const String kCustomFontNameKey = 'custom_font_name';
const String kLyricsTextScaleKey = 'lyrics_text_scale';
const String kCodaAccentKey = 'coda_accent';
const String kPaperModeKey = 'paper_mode';
const String kKeepPlayerColorKey = 'keep_player_color';
const String kPaperPagesKey = 'paper_pages';

double normalizeLyricsTextScale(num? value) =>
    value != null && value.isFinite ? value.toDouble().clamp(0.8, 1.4) : 1.0;
const String kLyricsBlurKey = 'lyrics_blur';

/// How strongly Mornye blurs the lyric lines around the current one: 0 turns
/// it off, 1 is the default.
double normalizeLyricsBlur(num? value) =>
    value != null && value.isFinite ? value.toDouble().clamp(0.0, 1.5) : 1.0;
const String kLyricsOffsetKey = 'lyrics_offset_ms';
const int kMaxLyricsOffsetMs = 2000;

/// How much later synced lyrics follow playback, in milliseconds, so they
/// match audio that reaches the ears late (such as over Bluetooth). Negative
/// values show them earlier.
int normalizeLyricsOffsetMs(num? value) => value != null && value.isFinite
    ? value.round().clamp(-kMaxLyricsOffsetMs, kMaxLyricsOffsetMs)
    : 0;
const String kMornyeGlassClarityKey = 'mornye_glass_clarity';
const String kMornyeGlassOutlinesKey = 'mornye_glass_outlines';
const String kMornyeFullLiquidGlassKey = 'mornye_full_liquid_glass';
const double kDefaultMornyeGlassClarity = 0.75;

double normalizeMornyeGlassClarity(num? value) =>
    value != null && value.isFinite
    ? value.toDouble().clamp(0.0, 1.0)
    : kDefaultMornyeGlassClarity;

enum AppThemeStyle {
  material,
  mornye,

  /// The iOS 9 look. It draws over Mornye's Cupertino wiring, so whatever
  /// that style can do, this one can.
  coda;

  /// Whether the style builds a [MornyeTheme] instead of a Material one.
  bool get isCupertino => this != material;
}

enum MornyeAccent { red, orange, green, teal, blue, purple, pink }

MornyeAccent mornyeAccentFromString(String? value) =>
    MornyeAccent.values.firstWhere(
      (accent) => accent.name == value,
      orElse: () => MornyeAccent.blue,
    );

/// Coda keeps an accent of its own: the pink of the iOS 9 Music app until
/// the person picks another.
MornyeAccent codaAccentFromString(String? value) =>
    MornyeAccent.values.asNameMap()[value] ?? MornyeAccent.pink;

/// Stands in for Coda in tests of the other styles, which name no style.
@visibleForTesting
AppThemeStyle Function()? debugDefaultAppThemeStyle;

/// Style used until the person picks one.
AppThemeStyle defaultAppThemeStyle() =>
    debugDefaultAppThemeStyle?.call() ?? AppThemeStyle.coda;

AppThemeStyle themeStyleFromString(String? value) => AppThemeStyle.values
    .firstWhere((style) => style.name == value, orElse: defaultAppThemeStyle);

/// Fallback seed when dynamic color and a custom seed are unavailable.
const int kDefaultSeedColor = 0xFF1DB954;

class ThemeSettings {
  final ThemeMode themeMode;
  final bool useDynamicColor;
  final int seedColorValue;
  final bool useAmoled;
  final bool softLightBackground;
  final AppThemeStyle style;
  final MornyeAccent mornyeAccent;
  final MornyeAccent codaAccent;

  /// Draws every style for an e-ink screen: black on white, without motion,
  /// blur or gradients.
  final bool paperMode;

  /// Turns lists by whole pages in [paperMode] instead of scrolling them.
  final bool paperPages;

  /// Leaves the status bar and the small player in the colors of the cover
  /// while Coda's player is closed.
  final bool keepPlayerColor;
  final bool useSystemFont;
  final String customFontId;
  final String customFontName;
  final double lyricsTextScale;
  final double lyricsBlur;
  final int lyricsOffsetMs;
  final double mornyeGlassClarity;
  final bool mornyeGlassOutlines;
  final bool mornyeFullLiquidGlass;

  const ThemeSettings({
    this.themeMode = ThemeMode.system,
    this.useDynamicColor = true,
    this.seedColorValue = kDefaultSeedColor,
    this.useAmoled = false,
    this.softLightBackground = false,
    this.style = AppThemeStyle.material,
    this.mornyeAccent = MornyeAccent.blue,
    this.codaAccent = MornyeAccent.pink,
    this.paperMode = false,
    this.paperPages = true,
    this.keepPlayerColor = false,
    this.useSystemFont = false,
    this.customFontId = '',
    this.customFontName = '',
    this.lyricsTextScale = 1,
    this.lyricsBlur = 1,
    this.lyricsOffsetMs = 0,
    this.mornyeGlassClarity = kDefaultMornyeGlassClarity,
    this.mornyeGlassOutlines = true,
    this.mornyeFullLiquidGlass = false,
  });

  Color get seedColor => Color(seedColorValue);

  /// Paper has no dark side: a black page smears and ghosts on e-ink.
  ThemeMode get effectiveThemeMode => paperMode ? ThemeMode.light : themeMode;

  /// The accent of the Cupertino style in use.
  MornyeAccent get activeAccent =>
      style == AppThemeStyle.coda ? codaAccent : mornyeAccent;

  ThemeSettings copyWith({
    ThemeMode? themeMode,
    bool? useDynamicColor,
    int? seedColorValue,
    bool? useAmoled,
    bool? softLightBackground,
    AppThemeStyle? style,
    MornyeAccent? mornyeAccent,
    MornyeAccent? codaAccent,
    bool? paperMode,
    bool? paperPages,
    bool? keepPlayerColor,
    bool? useSystemFont,
    String? customFontId,
    String? customFontName,
    double? lyricsTextScale,
    double? lyricsBlur,
    int? lyricsOffsetMs,
    double? mornyeGlassClarity,
    bool? mornyeGlassOutlines,
    bool? mornyeFullLiquidGlass,
  }) {
    return ThemeSettings(
      themeMode: themeMode ?? this.themeMode,
      useDynamicColor: useDynamicColor ?? this.useDynamicColor,
      seedColorValue: seedColorValue ?? this.seedColorValue,
      useAmoled: useAmoled ?? this.useAmoled,
      softLightBackground: softLightBackground ?? this.softLightBackground,
      style: style ?? this.style,
      mornyeAccent: mornyeAccent ?? this.mornyeAccent,
      codaAccent: codaAccent ?? this.codaAccent,
      paperMode: paperMode ?? this.paperMode,
      paperPages: paperPages ?? this.paperPages,
      keepPlayerColor: keepPlayerColor ?? this.keepPlayerColor,
      useSystemFont: useSystemFont ?? this.useSystemFont,
      customFontId: customFontId ?? this.customFontId,
      customFontName: customFontName ?? this.customFontName,
      lyricsTextScale: normalizeLyricsTextScale(
        lyricsTextScale ?? this.lyricsTextScale,
      ),
      lyricsBlur: normalizeLyricsBlur(lyricsBlur ?? this.lyricsBlur),
      lyricsOffsetMs: normalizeLyricsOffsetMs(
        lyricsOffsetMs ?? this.lyricsOffsetMs,
      ),
      mornyeGlassClarity: normalizeMornyeGlassClarity(
        mornyeGlassClarity ?? this.mornyeGlassClarity,
      ),
      mornyeGlassOutlines: mornyeGlassOutlines ?? this.mornyeGlassOutlines,
      mornyeFullLiquidGlass:
          mornyeFullLiquidGlass ?? this.mornyeFullLiquidGlass,
    );
  }

  Map<String, dynamic> toJson() => {
    kThemeModeKey: themeMode.name,
    kUseDynamicColorKey: useDynamicColor,
    kSeedColorKey: seedColorValue,
    kUseAmoledKey: useAmoled,
    kSoftLightBackgroundKey: softLightBackground,
    kThemeStyleKey: style.name,
    kMornyeAccentKey: mornyeAccent.name,
    kCodaAccentKey: codaAccent.name,
    kPaperModeKey: paperMode,
    kPaperPagesKey: paperPages,
    kKeepPlayerColorKey: keepPlayerColor,
    kUseSystemFontKey: useSystemFont,
    kCustomFontIdKey: customFontId,
    kCustomFontNameKey: customFontName,
    kLyricsTextScaleKey: lyricsTextScale,
    kLyricsBlurKey: lyricsBlur,
    kLyricsOffsetKey: lyricsOffsetMs,
    kMornyeGlassClarityKey: mornyeGlassClarity,
    kMornyeGlassOutlinesKey: mornyeGlassOutlines,
    kMornyeFullLiquidGlassKey: mornyeFullLiquidGlass,
  };

  factory ThemeSettings.fromJson(Map<String, dynamic> json) {
    return ThemeSettings(
      themeMode: themeModeFromString(json[kThemeModeKey] as String?),
      useDynamicColor: json[kUseDynamicColorKey] as bool? ?? true,
      seedColorValue: json[kSeedColorKey] as int? ?? kDefaultSeedColor,
      useAmoled: json[kUseAmoledKey] as bool? ?? false,
      softLightBackground: json[kSoftLightBackgroundKey] as bool? ?? false,
      style: themeStyleFromString(json[kThemeStyleKey] as String?),
      mornyeAccent: mornyeAccentFromString(json[kMornyeAccentKey] as String?),
      codaAccent: codaAccentFromString(json[kCodaAccentKey] as String?),
      paperMode: json[kPaperModeKey] as bool? ?? false,
      paperPages: json[kPaperPagesKey] as bool? ?? true,
      keepPlayerColor: json[kKeepPlayerColorKey] as bool? ?? false,
      useSystemFont: json[kUseSystemFontKey] as bool? ?? false,
      customFontId: json[kCustomFontIdKey] as String? ?? '',
      customFontName: json[kCustomFontNameKey] as String? ?? '',
      lyricsTextScale: normalizeLyricsTextScale(
        json[kLyricsTextScaleKey] as num?,
      ),
      lyricsBlur: normalizeLyricsBlur(json[kLyricsBlurKey] as num?),
      lyricsOffsetMs: normalizeLyricsOffsetMs(json[kLyricsOffsetKey] as num?),
      mornyeGlassClarity: normalizeMornyeGlassClarity(
        json[kMornyeGlassClarityKey] as num?,
      ),
      mornyeGlassOutlines: json[kMornyeGlassOutlinesKey] as bool? ?? true,
      mornyeFullLiquidGlass: json[kMornyeFullLiquidGlassKey] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ThemeSettings &&
        other.themeMode == themeMode &&
        other.useDynamicColor == useDynamicColor &&
        other.seedColorValue == seedColorValue &&
        other.useAmoled == useAmoled &&
        other.softLightBackground == softLightBackground &&
        other.style == style &&
        other.mornyeAccent == mornyeAccent &&
        other.codaAccent == codaAccent &&
        other.paperMode == paperMode &&
        other.paperPages == paperPages &&
        other.keepPlayerColor == keepPlayerColor &&
        other.useSystemFont == useSystemFont &&
        other.customFontId == customFontId &&
        other.customFontName == customFontName &&
        other.lyricsTextScale == lyricsTextScale &&
        other.lyricsBlur == lyricsBlur &&
        other.lyricsOffsetMs == lyricsOffsetMs &&
        other.mornyeGlassClarity == mornyeGlassClarity &&
        other.mornyeGlassOutlines == mornyeGlassOutlines &&
        other.mornyeFullLiquidGlass == mornyeFullLiquidGlass;
  }

  @override
  int get hashCode =>
      themeMode.hashCode ^
      useDynamicColor.hashCode ^
      seedColorValue.hashCode ^
      useAmoled.hashCode ^
      softLightBackground.hashCode ^
      style.hashCode ^
      mornyeAccent.hashCode ^
      Object.hash(codaAccent, paperMode, paperPages, keepPlayerColor) ^
      useSystemFont.hashCode ^
      customFontId.hashCode ^
      customFontName.hashCode ^
      lyricsTextScale.hashCode ^
      lyricsBlur.hashCode ^
      lyricsOffsetMs.hashCode ^
      mornyeGlassClarity.hashCode ^
      mornyeGlassOutlines.hashCode ^
      mornyeFullLiquidGlass.hashCode;
}

ThemeMode themeModeFromString(String? value) {
  if (value == null) return ThemeMode.system;
  return ThemeMode.values.firstWhere(
    (e) => e.name == value,
    orElse: () => ThemeMode.system,
  );
}
