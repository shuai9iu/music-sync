import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

class AppTheme {
  static const Color defaultSeed = Color(0xFF3F51B5);

  static ThemeData build(Brightness brightness, {Color seedColor = defaultSeed}) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      progressIndicatorTheme: const ProgressIndicatorThemeData(year2023: false),
      sliderTheme: const SliderThemeData(year2023: false),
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
        scrolledUnderElevation: 1,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
      ),
      cardTheme: CardThemeData(
        elevation: brightness == Brightness.light ? 1.5 : 1.0,
        shadowColor: scheme.shadow.withValues(
          alpha: brightness == Brightness.light ? 0.14 : 0.35,
        ),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(
              alpha: brightness == Brightness.light ? 0.8 : 0.55,
            ),
          ),
        ),
        color: brightness == Brightness.light
            ? scheme.surfaceContainerLowest
            : scheme.surfaceContainerHigh,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        height: 68,
        indicatorShape: StadiumBorder(),
      ),
    );
    return withM3ETheme(base);
  }
}
