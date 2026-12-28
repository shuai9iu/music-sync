import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../core/models/app_settings.dart';

/// Keep the same widget tree above the Navigator when switching styles.
/// Shared routes, web views, playback and the current tab stay mounted.
class AppUi extends InheritedWidget {
  AppUi({
    super.key,
    required this.style,
    required ThemeData theme,
    required Widget child,
  }) : super(
         child: mx.MiuixTheme(
           data: _theme(theme),
           child: mx.MiuixContentColor(
             color: theme.colorScheme.onSurface,
             child: child,
           ),
         ),
       );

  final UiStyle style;

  static bool isMiuix(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppUi>()?.style ==
      UiStyle.miuix;

  @override
  bool updateShouldNotify(AppUi oldWidget) => oldWidget.style != style;

  // Use HyperOS surfaces and text contrast. Only the accent follows the
  // platform, custom seed or wallpaper selected by the user.
  static mx.MiuixThemeData _theme(ThemeData theme) {
    final c = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final native = dark ? mx.darkColorScheme() : mx.lightColorScheme();
    final colors = native.copy(
      primary: c.primary,
      onPrimary: c.onPrimary,
      primaryVariant: c.primary,
      onPrimaryVariant: Color.lerp(c.primary, c.surface, .6),
      primaryContainer: c.primary,
      onPrimaryContainer: c.onPrimary,
      disabledPrimary: c.primary.withValues(alpha: .28),
      disabledPrimaryButton: c.primary.withValues(alpha: .28),
      disabledOnPrimaryButton: c.onPrimary,
      disabledPrimarySlider: c.primary.withValues(alpha: .28),
      tertiaryContainer: c.primaryContainer,
      onTertiaryContainer: c.onPrimaryContainer,
      tertiaryContainerVariant: c.primaryContainer,
      sliderKeyPoint: c.onSurface.withValues(alpha: .24),
      sliderKeyPointForeground: c.onPrimary.withValues(alpha: .6),
      sliderBackground: c.onSurface.withValues(alpha: dark ? .22 : .12),
      onSurfaceVariantSummary: c.onSurfaceVariant,
      onBackgroundVariant: native.onSurfaceVariantSummary,
      surface: theme.scaffoldBackgroundColor,
      surfaceContainer: theme.cardTheme.color,
      background: theme.scaffoldBackgroundColor,
    );
    return dark
        ? mx.MiuixThemeData.dark(colors: colors)
        : mx.MiuixThemeData.light(colors: colors);
  }
}
