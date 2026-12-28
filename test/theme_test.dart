import 'dart:io';
import 'dart:typed_data';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/main.dart';
import 'package:music_sync/ui/screens/theme_screen.dart';

class _State extends AppState {
  @override
  Future<void> init() async {}
  @override
  AppSettings settings = const AppSettings();
  @override
  Future<void> updateSettings(AppSettings next) async {
    settings = next;
    notifyListeners();
  }
}

void main() {
  test(
    'legacy settings follow platform and saved colors survive reload',
    () async {
      final old = AppSettings.fromJson({'themeMode': 'dark'});
      expect(old.colorSource, ThemeColorSource.platform);
      expect(old.amoledDark, isFalse);
      final dir = await Directory.systemTemp.createTemp('theme-test');
      addTearDown(() => dir.delete(recursive: true));
      await ConfigStore(baseDirectory: dir).saveSettings(
        old.copyWith(
          colorSource: ThemeColorSource.custom,
          customMonochrome: true,
          amoledDark: true,
          customColor: const Color(0xff123456),
        ),
      );
      final saved = await ConfigStore(baseDirectory: dir).loadSettings();
      expect(saved.themeMode, ThemeMode.dark);
      expect(saved.colorSource, ThemeColorSource.custom);
      expect(saved.customMonochrome, isTrue);
      expect(saved.amoledDark, isTrue);
      expect(saved.customColor, const Color(0xff123456));
    },
  );

  test('legacy monochrome becomes a custom selection', () {
    final settings = AppSettings.fromJson({'colorSource': 'monochrome'});
    expect(settings.colorSource, ThemeColorSource.custom);
    expect(settings.customMonochrome, isTrue);
    expect(settings.toJson()['colorSource'], 'custom');
  });

  testWidgets(
    'monochrome is nested under custom colors and independent of AMOLED',
    (tester) async {
      final state = _State();
      addTearDown(state.dispose);
      await tester.pumpWidget(MaterialApp(home: ThemeScreen(appState: state)));
      Future<void> choose(String label) async {
        final item = label.startsWith('#') || label == '黑白灰'
            ? find.byTooltip(label)
            : find.text(label);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      expect(find.byType(RadioListTile<ThemeColorSource>), findsNWidgets(3));
      expect(find.byTooltip('黑白灰'), findsNothing);
      await choose('自定义颜色');
      await choose('黑白灰');
      expect(state.settings.colorSource, ThemeColorSource.custom);
      expect(state.settings.customMonochrome, isTrue);
      expect(find.byTooltip('#3F51B5'), findsOneWidget);
      expect(find.text('彩色'), findsNothing);
      expect(state.settings.amoledDark, isFalse);
      await choose('AMOLED 暗夜模式');
      expect(state.settings.amoledDark, isTrue);
      expect(state.settings.themeMode, ThemeMode.system);
      await choose('跟随音乐平台');
      expect(state.settings.colorSource, ThemeColorSource.platform);
      expect(find.byTooltip('黑白灰'), findsNothing);
      expect(state.settings.amoledDark, isTrue);
      await choose('自定义颜色');
      expect(state.settings.customMonochrome, isTrue);
      await choose('#3F51B5');
      expect(state.settings.customMonochrome, isFalse);
      expect(find.text('#3F51B5'), findsOneWidget);
    },
  );

  test('monochrome keeps accents and surfaces neutral in both modes', () {
    for (final brightness in Brightness.values) {
      final scheme = AppTheme.build(
        brightness,
        settings: const AppSettings(
          colorSource: ThemeColorSource.custom,
          customMonochrome: true,
        ),
        platformColor: Colors.red,
        wallpaper: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: brightness,
        ),
      ).colorScheme;
      for (final color in [
        scheme.primary,
        scheme.onPrimary,
        scheme.primaryContainer,
        scheme.secondary,
        scheme.secondaryContainer,
        scheme.tertiary,
        scheme.surface,
        scheme.surfaceContainerHigh,
        scheme.onSurface,
      ]) {
        expect(color.r, color.g, reason: color.toString());
        expect(color.g, color.b, reason: color.toString());
      }
      expect(scheme.primary, isNot(scheme.onPrimary));
    }
  });

  test('AMOLED only changes dark surfaces and preserves each accent', () {
    for (final source in ThemeColorSource.values) {
      final settings = AppSettings(colorSource: source);
      for (final brightness in Brightness.values) {
        final wallpaper = ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: brightness,
        );
        final normal = AppTheme.build(
          brightness,
          settings: settings,
          wallpaper: wallpaper,
        );
        final amoled = AppTheme.build(
          brightness,
          settings: settings.copyWith(amoledDark: true),
          wallpaper: wallpaper,
        );
        expect(amoled.colorScheme.primary, normal.colorScheme.primary);
        if (brightness == Brightness.light) {
          expect(amoled.colorScheme, normal.colorScheme);
          expect(
            amoled.scaffoldBackgroundColor,
            normal.scaffoldBackgroundColor,
          );
        } else {
          expect(normal.scaffoldBackgroundColor, isNot(Colors.black));
          expect(amoled.scaffoldBackgroundColor, Colors.black);
          expect(amoled.colorScheme.surface, Colors.black);
          expect(amoled.appBarTheme.backgroundColor, Colors.black);
          expect(amoled.navigationBarTheme.backgroundColor, Colors.black);
          expect(amoled.cardTheme.color, isNot(Colors.black));
        }
      }
    }
  });

  testWidgets('custom hex selection survives switching sources', (
    tester,
  ) async {
    final state = _State();
    addTearDown(state.dispose);
    await tester.pumpWidget(MaterialApp(home: ThemeScreen(appState: state)));
    await tester.ensureVisible(find.text('自定义颜色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义颜色'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('#3F51B5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('#3F51B5'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '#007766');
    await tester.pump();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(state.settings.customColor, const Color(0xff007766));
    await tester.ensureVisible(find.text('壁纸莫奈取色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('壁纸莫奈取色'));
    await tester.pumpAndSettle();
    expect(state.settings.colorSource, ThemeColorSource.wallpaper);
    expect(state.settings.customColor, const Color(0xff007766));
  });

  testWidgets('platform fallback and custom seed apply to app', (tester) async {
    final state = _State();
    addTearDown(state.dispose);
    await tester.pumpWidget(MusicSyncApp(appState: state));
    Color primary() => tester
        .widget<MaterialApp>(find.byType(MaterialApp))
        .theme!
        .colorScheme
        .primary;
    final original = primary();
    await state.updateSettings(
      state.settings.copyWith(colorSource: ThemeColorSource.wallpaper),
    );
    await tester.pump();
    expect(primary(), original);
    await state.updateSettings(
      state.settings.copyWith(colorSource: ThemeColorSource.custom),
    );
    await tester.pump();
    expect(
      primary(),
      ColorScheme.fromSeed(seedColor: state.settings.customColor).primary,
    );
    expect(primary(), isNot(original));
  });

  testWidgets('Android dynamic palette supplies both modes', (tester) async {
    final state = _State();
    addTearDown(state.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      DynamicColorPlugin.channel,
      (_) async => Int32List.fromList(List.filled(65, 0xff128456)),
    );
    state.settings = state.settings.copyWith(
      colorSource: ThemeColorSource.wallpaper,
    );
    await tester.pumpWidget(MusicSyncApp(appState: state));
    await tester.pump();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme!.colorScheme.primary, const Color(0xff128456));
    expect(app.darkTheme!.colorScheme.primary, const Color(0xff128456));
  });
}
