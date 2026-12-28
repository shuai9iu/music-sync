import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../core/models/app_settings.dart';

class AppTheme {
  static const Color defaultSeed = Color(0xFF3F51B5);

  static ThemeData build(
    Brightness brightness, {
    AppSettings settings = const AppSettings(),
    Color platformColor = defaultSeed,
    ColorScheme? wallpaper,
  }) {
    final isLight = brightness == Brightness.light;
    final amoled = !isLight && settings.amoledDark;
    final colors = switch (settings.colorSource) {
      ThemeColorSource.miuix =>
        isLight ? const ColorScheme.light() : const ColorScheme.dark(),
      ThemeColorSource.custom when settings.customMonochrome =>
        ColorScheme.fromSeed(
          seedColor: Colors.black,
          dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
          brightness: brightness,
        ),
      ThemeColorSource.custom => ColorScheme.fromSeed(
        seedColor: settings.customColor,
        brightness: brightness,
      ),
      ThemeColorSource.wallpaper when wallpaper != null => wallpaper,
      ThemeColorSource.platform || ThemeColorSource.wallpaper =>
        ColorScheme.fromSeed(seedColor: platformColor, brightness: brightness),
    };
    // Keep controls and raised surfaces distinguishable against pure black.
    final material = amoled
        ? colors.copyWith(
            surface: Colors.black,
            surfaceDim: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xff0a0a0a),
            surfaceContainer: const Color(0xff111111),
            surfaceContainerHigh: const Color(0xff191919),
            surfaceContainerHighest: const Color(0xff262626),
            surfaceTint: Colors.transparent,
          )
        : colors;
    final miuix = settings.uiStyle == UiStyle.miuix;
    final scheme = miuix
        ? _miuixScheme(material, settings, platformColor, wallpaper)
        : material;
    final page = isLight && !miuix
        ? scheme.surfaceContainerLow
        : scheme.surface;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: page,
      progressIndicatorTheme: const ProgressIndicatorThemeData(year2023: false),
      sliderTheme: const SliderThemeData(year2023: false),
      switchTheme: SwitchThemeData(
        thumbIcon: WidgetStateProperty.resolveWith<Icon?>((states) {
          if (states.contains(WidgetState.selected)) {
            return const Icon(Icons.check_rounded);
          }
          return const Icon(Icons.close_rounded);
        }),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: page,
        foregroundColor: scheme.onSurface,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        color: isLight
            ? scheme.surfaceContainerLowest
            : scheme.surfaceContainerHigh,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: amoled
            ? Colors.black
            : isLight
            ? scheme.surfaceContainer
            : scheme.surfaceContainerHigh,
        indicatorShape: const StadiumBorder(),
      ),
    );
    if (!miuix) return withM3ETheme(base);
    final card = scheme.surfaceContainer;
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    return withM3ETheme(
      base.copyWith(
        cardTheme: base.cardTheme.copyWith(color: card),
        splashFactory: NoSplash.splashFactory,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(shape: buttonShape),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(shape: buttonShape),
        ),
        dialogTheme: DialogThemeData(
          barrierColor: (isLight ? mx.lightColorScheme() : mx.darkColorScheme())
              .windowDimming,
          backgroundColor: card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: card,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
        ),
      ),
    );
  }

  // Only the accent follows a music platform or a wallpaper. Surfaces,
  // ink and secondary actions stay neutral even on shared Material routes.
  static ColorScheme _miuixScheme(
    ColorScheme scheme,
    AppSettings settings,
    Color platformColor,
    ColorScheme? wallpaper,
  ) {
    final light = scheme.brightness == Brightness.light;
    final native = light ? mx.lightColorScheme() : mx.darkColorScheme();
    final amoled = !light && settings.amoledDark;
    final surface = light
        ? Colors.white
        : amoled
        ? Colors.black
        : const Color(0xff101010);
    final card = light
        ? native.surface
        : amoled
        ? scheme.surfaceContainerHigh
        : native.surfaceContainer;
    final seed = switch (settings.colorSource) {
      ThemeColorSource.miuix => native.primary,
      ThemeColorSource.custom when settings.customMonochrome =>
        light ? Colors.black : Colors.white,
      ThemeColorSource.custom => settings.customColor,
      ThemeColorSource.wallpaper => wallpaper?.primary ?? platformColor,
      ThemeColorSource.platform => platformColor,
    };
    // Keep even a very pale or very dark user swatch visible on its surface.
    final accent = _contrastingAccent(seed, card);
    final ink = accent.computeLuminance() > .30 ? Colors.black : Colors.white;
    final subtle = Color.alphaBlend(
      accent.withValues(alpha: light ? .10 : .20),
      card,
    );
    final text = Color.alphaBlend(native.onSurfaceVariantSummary, card);
    return scheme.copyWith(
      primary: accent,
      onPrimary: ink,
      primaryContainer: subtle,
      onPrimaryContainer: _contrastingAccent(accent, subtle, minimum: 4.5),
      secondary: native.onSurface,
      onSecondary: surface,
      secondaryContainer: native.secondaryVariant,
      onSecondaryContainer: native.onSurface,
      tertiary: accent,
      onTertiary: ink,
      tertiaryContainer: subtle,
      onTertiaryContainer: native.onSurface,
      surface: surface,
      onSurface: native.onSurface,
      onSurfaceVariant: text,
      surfaceDim: card,
      surfaceBright: light ? surface : native.surfaceContainerHighest,
      surfaceContainerLowest: surface,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: light ? native.secondaryVariant : card,
      surfaceContainerHighest: native.surfaceContainerHighest,
      surfaceTint: Colors.transparent,
      outline: text,
      outlineVariant: native.dividerLine,
      inverseSurface: native.onSurface,
      onInverseSurface: surface,
      inversePrimary: light ? Colors.white : Colors.black,
      error: native.error,
      onError: native.onError,
      errorContainer: native.errorContainer,
      onErrorContainer: native.onErrorContainer,
    );
  }

  static Color _contrastingAccent(
    Color seed,
    Color background, {
    double minimum = 3,
  }) {
    final luminance = background.computeLuminance();
    final dark = luminance < .18;
    for (var i = 0; i < 20; i++) {
      final color = Color.lerp(
        seed,
        dark ? Colors.white : Colors.black,
        i / 20,
      )!;
      final value = color.computeLuminance();
      final contrast = (value + .05) / (luminance + .05);
      if (contrast >= minimum || 1 / contrast >= minimum) return color;
    }
    return dark ? Colors.white : Colors.black;
  }
}
