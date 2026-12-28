import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/app/ui_style.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/playlist.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/core/services/device_storage.dart';
import 'package:music_sync/core/services/update_service.dart';
import 'package:music_sync/main.dart';
import 'package:music_sync/ui/home_shell.dart';
import 'package:music_sync/ui/screens/settings_screen.dart';
import 'package:music_sync/ui/screens/sync_manager_screen.dart';
import 'package:music_sync/ui/screens/theme_screen.dart';
import 'package:music_sync/ui/widgets/expressive_shapes.dart';

class _ShellState extends AppState {
  @override
  bool get initialized => true;

  @override
  Future<void> init() async {}

  @override
  Future<ReleaseInfo?> checkForUpdates() async => null;

  @override
  bool checkingUpdate = false;

  @override
  List<PlaylistSummary> bookmarkedPlaylists = [];

  @override
  AppSettings settings = const AppSettings();

  @override
  Future<void> updateSettings(AppSettings next) async {
    settings = next;
    notifyListeners();
  }
}

void main() {
  testWidgets('Miuix update check uses the native progress indicator', (
    tester,
  ) async {
    final state = _ShellState()
      ..settings = const AppSettings(uiStyle: UiStyle.miuix)
      ..checkingUpdate = true;
    addTearDown(state.dispose);
    await tester.pumpWidget(MusicSyncApp(appState: state));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pump(const Duration(milliseconds: 500));
    final settings = find.byType(SettingsScreen);
    await tester.scrollUntilVisible(
      find.text('检查更新'),
      280,
      scrollable: find
          .descendant(of: settings, matching: find.byType(Scrollable))
          .first,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.descendant(
        of: settings,
        matching: find.byType(mx.MiuixInfiniteProgressIndicator),
      ),
      findsOneWidget,
    );
    state.checkingUpdate = false;
    await state.updateSettings(state.settings);
    await tester.pumpAndSettle();
    expect(find.byType(mx.MiuixInfiniteProgressIndicator), findsNothing);
  });

  testWidgets('Miuix browses the device and configures a playlist folder', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(492, 853);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final device = Directory.systemTemp.createTempSync('music-sync-test-');
    addTearDown(() => device.deleteSync(recursive: true));
    Directory('${device.path}/Music').createSync();
    final state = _ShellState()
      ..settings = const AppSettings(uiStyle: UiStyle.miuix)
      ..bookmarkedPlaylists = [
        const PlaylistSummary(platformId: 'qq', playlistId: '1', title: '测试歌单'),
      ];
    addTearDown(state.dispose);
    final theme = AppTheme.build(Brightness.light, settings: state.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (_, child) =>
            AppUi(style: UiStyle.miuix, theme: theme, child: child!),
        home: Scaffold(
          body: SyncManagerScreen(
            appState: state,
            pickDevice: (_) async =>
                (root: DeviceFolder(device.path), name: '随身听'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(String label, {String? afterRead}) async {
      await tester.tap(find.text(label).last);
      await tester.pump();
      if (afterRead != null) {
        final ready = switch (afterRead) {
          '重新扫描' || '文件夹设置' => find.byTooltip(afterRead),
          _ => find.text(afterRead),
        };
        // Filesystem reads complete on the real event loop.
        for (
          var attempt = 0;
          attempt < 100 && ready.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(ready, findsWidgets);
      }
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    }

    await tap('打开随身听', afterRead: '重新扫描');
    await tap('设备音乐');
    expect(find.text('添加歌单'), findsNothing);
    expect(find.byType(mx.MiuixTextField), findsOneWidget);
    await tap('歌单');
    await tap('添加歌单', afterRead: 'Music');
    expect(find.text('选择同步文件夹'), findsOneWidget);
    await tap('Music');
    await tap('使用此文件夹', afterRead: '选择要同步的歌单');
    expect(find.byType(mx.MiuixCheckbox), findsWidgets);
    await tap('测试歌单');
    await tap('确定');
    expect(find.text('同步文件夹设置'), findsOneWidget);
    expect(find.byType(mx.MiuixWindowDropdownPreference), findsOneWidget);
    expect(find.byType(mx.MiuixSwitchPreference), findsNWidgets(2));
    await tap('输出格式');
    await tester.tap(find.textContaining('MP3 省空间').last);
    await tester.pumpAndSettle();
    await tap('下载 LRC 歌词');
    await tap('保存设置', afterRead: '文件夹设置');
    expect(find.text('测试歌单'), findsOneWidget);
    await tester.tap(find.byTooltip('文件夹设置'));
    await tester.pumpAndSettle();
    expect(find.text('编辑同步设置'), findsOneWidget);
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    await tap('编辑同步设置');
    expect(find.textContaining('MP3 省空间'), findsOneWidget);
    expect(
      tester
          .widget<mx.MiuixSwitchPreference>(
            find.byType(mx.MiuixSwitchPreference).first,
          )
          .value,
      isTrue,
    );
    await tap('取消');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('UI style defaults to MD3 and survives a new config store', () async {
    expect(AppSettings.fromJson({}).uiStyle, UiStyle.md3);
    expect(AppSettings.fromJson({'uiStyle': 'unknown'}).uiStyle, UiStyle.md3);
    final dir = await Directory.systemTemp.createTemp('music-style');
    addTearDown(() => dir.delete(recursive: true));
    await ConfigStore(baseDirectory: dir).saveSettings(
      const AppSettings(uiStyle: UiStyle.miuix).copyWith(amoledDark: true),
    );
    final saved = await ConfigStore(baseDirectory: dir).loadSettings();
    expect(saved.uiStyle, UiStyle.miuix);
    expect(saved.amoledDark, isTrue);
  });

  test('Miuix defaults to white and blue, respecting explicit choices', () {
    final original = AppSettings.fromJson(const {});
    final settings = AppSettings.fromJson(
      original.copyWith(uiStyle: UiStyle.miuix).toJson(),
    );
    expect(settings.colorSource, ThemeColorSource.miuix);
    expect(settings.themeMode, ThemeMode.light);
    final light = AppTheme.build(
      Brightness.light,
      settings: settings,
      platformColor: Colors.red,
    );
    expect(light.scaffoldBackgroundColor, Colors.white);
    expect(light.colorScheme.surface, Colors.white);
    expect(light.colorScheme.primary, mx.lightColorScheme().primary);
    final md3 = settings.copyWith(uiStyle: UiStyle.md3);
    expect(md3.colorSource, ThemeColorSource.platform);
    expect(md3.themeMode, ThemeMode.system);
    final chosen = AppSettings.fromJson(
      settings
          .copyWith(
            themeMode: ThemeMode.system,
            colorSource: ThemeColorSource.platform,
          )
          .toJson(),
    );
    expect(chosen.themeMode, ThemeMode.system);
    expect(chosen.colorSource, ThemeColorSource.platform);
    expect(
      AppTheme.build(
        Brightness.light,
        settings: chosen,
        platformColor: const Color(0xffd92232),
      ).colorScheme.primary,
      const Color(0xffd92232),
    );
    for (final brightness in Brightness.values) {
      for (final color in [Colors.black, Colors.white]) {
        final scheme = AppTheme.build(
          brightness,
          settings: settings.copyWith(
            colorSource: ThemeColorSource.custom,
            customColor: color,
          ),
        ).colorScheme;
        expect(scheme.primary, isNot(scheme.surface));
        expect(scheme.primary, isNot(scheme.onPrimary));
        expect(scheme.primary.r, scheme.primary.g);
        expect(scheme.primary.g, scheme.primary.b);
      }
    }
  });

  testWidgets(
    'Miuix desktop platform switch and rail preserve the link draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1268, 714);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final state = _ShellState()
        ..settings = const AppSettings(
          uiStyle: UiStyle.miuix,
          colorSource: ThemeColorSource.custom,
          customMonochrome: true,
        )
        ..bookmarkedPlaylists = List.generate(
          60,
          (i) => PlaylistSummary(
            platformId: 'qq',
            playlistId: '$i',
            title: '收藏歌单 $i',
          ),
        );
      addTearDown(state.dispose);
      await tester.pumpWidget(MusicSyncApp(appState: state));
      await tester.pumpAndSettle();
      await tester.tap(find.text('链接解析'));
      await tester.pumpAndSettle();
      final input = find.descendant(
        of: find.byType(mx.MiuixTextField),
        matching: find.byType(EditableText),
      );
      await tester.enterText(input, '12345');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(mx.MiuixWindowIconDropdownMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text('QQ 音乐').last);
      await tester.pumpAndSettle();
      expect(state.activePlatform.id, 'qq');
      expect(find.text('收藏歌单 0'), findsOneWidget);
      expect(find.text('收藏歌单 59'), findsNothing);
      final rail = find.byType(mx.MiuixNavigationRail);
      final expanded = tester.getSize(rail).width;
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is mx.MiuixIcon && w.vector == mx.MiuixIcons.basic.sidebar,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(rail).width, lessThan(expanded));
      expect(find.text('12345'), findsOneWidget);
      await tester.tap(find.byTooltip('清空'));
      await tester.pumpAndSettle();
      expect(find.text('12345'), findsNothing);
    },
  );

  for (final wide in [false, true]) {
    testWidgets(
      'Miuix navigation and player on ${wide ? "desktop" : "mobile"}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = wide
            ? const Size(1180, 800)
            : const Size(320, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final state = _ShellState()
          ..settings = const AppSettings(uiStyle: UiStyle.miuix);
        addTearDown(state.dispose);
        const track = Track(
          platformId: 'device',
          songId: '1',
          title: '界面测试曲目',
          artists: ['测试'],
          durationMs: 180000,
        );
        state.playerService.restoreState({
          'queue': [track.toJson()],
          'positionMs': 1234,
        });
        await tester.pumpWidget(MusicSyncApp(appState: state));
        await tester.pumpAndSettle();
        final tabs = find.byType(
          wide ? mx.MiuixNavigationRailItem : mx.MiuixNavigationBarItem,
        );
        expect(tabs, findsNWidgets(4));
        expect(find.byType(mx.MiuixInputField), findsOneWidget);
        await tester.enterText(
          find.descendant(
            of: find.byType(mx.MiuixInputField),
            matching: find.byType(EditableText),
          ),
          '保留搜索词',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('链接解析'));
        await tester.pumpAndSettle();
        expect(find.byType(mx.MiuixTextField), findsOneWidget);
        await tester.tap(find.text('搜索').first);
        await tester.pumpAndSettle();
        await tester.tap(tabs.at(1));
        await tester.pumpAndSettle();
        expect(find.text('下载队列为空'), findsOneWidget);
        await tester.tap(tabs.at(2));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(mx.MiuixButton, '打开随身听'), findsOneWidget);
        await tester.tap(tabs.at(3));
        await tester.pumpAndSettle();
        expect(find.byType(mx.MiuixSwitchPreference), findsWidgets);
        final threads = find.byType(mx.MiuixSlider);
        await tester.scrollUntilVisible(
          threads,
          260,
          scrollable: find
              .descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(threads).width, greaterThan(200));
        expect(find.byType(mx.MiuixWindowDropdownPreference), findsNWidgets(2));
        Future<void> openSetting(String title) async {
          final item = find.text(title);
          await Scrollable.ensureVisible(tester.element(item), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        await openSetting('优先下载音质');
        await tester.tap(find.text(AudioQuality.standard.label).last);
        await tester.pumpAndSettle();
        expect(state.settings.preferredQuality, AudioQuality.standard);
        await openSetting('自定义备用音源');
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(mx.MiuixCheckboxPreference), findsWidgets);
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        await tester.tap(tabs.first);
        await tester.pumpAndSettle();
        expect(find.text('保留搜索词'), findsOneWidget);
        final mini = find.byType(mx.MiuixLinearProgressIndicator);
        expect(tester.getSize(mini).width, greaterThan(180));
        await tester.tap(find.text(track.title));
        await tester.pumpAndSettle();
        if (!wide) {
          tester.view.physicalSize = const Size(320, 568);
          await tester.pumpAndSettle();
          final play = tester.getRect(find.byType(ExpressivePolygonPlayButton));
          expect(play.bottom, lessThanOrEqualTo(568 - 12));
        }
        await tester.tap(find.text(state.playerService.mediaLabel).last);
        await tester.pumpAndSettle();
        expect(find.byType(mx.MiuixListPopupContent), findsOneWidget);
        expect(find.text('播放时长'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text('关闭'), findsNothing);
        if (wide) {
          await tester.tapAt(const Offset(12, 12));
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(find.text('播放时长'), findsNothing);
        if (wide) {
          await tester.tap(find.text(state.playerService.mediaLabel).last);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('播放时长'), findsNothing);
        }
        final slider = find.byType(mx.MiuixSlider);
        expect(slider, findsOneWidget);
        final rect = tester.getRect(slider);
        expect(rect.width, greaterThan(240));
        expect(rect.height, greaterThan(0));
        await tester.tapAt(rect.center);
        await tester.pumpAndSettle();
        expect(state.playerService.position.inMilliseconds, closeTo(90000, 5));
        expect(find.text('01:30'), findsOneWidget);
        await tester.dragFrom(rect.center, Offset(rect.width * .25, 0));
        await tester.pumpAndSettle();
        expect(
          state.playerService.position.inMilliseconds,
          inInclusiveRange(134000, 142000),
        );
        await state.playerService.seek(const Duration(milliseconds: 1234));
        await tester.pumpAndSettle();
        final listTab = find.text(wide ? '播放列表 (1)' : '列表');
        expect(tester.getCenter(listTab).dy, lessThan(60));
        await tester.tap(listTab);
        await tester.pumpAndSettle();
        expect(find.text('播放来源'), findsOneWidget);
        await tester.tap(find.text('歌词'));
        await tester.pumpAndSettle();
        expect(find.text('暂无歌词'), findsOneWidget);
        await tester.tap(find.byTooltip('收起播放器'));
        await tester.pumpAndSettle();
        await state.updateSettings(
          state.settings.copyWith(uiStyle: UiStyle.md3),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SearchBar), findsOneWidget);
        expect(find.text('保留搜索词'), findsOneWidget);
        expect(state.playerService.currentTrack?.songId, track.songId);
        expect(state.playerService.position.inMilliseconds, 1234);
      },
    );

    testWidgets('switch UI in the live ${wide ? "desktop" : "mobile"} shell', (
      tester,
    ) async {
      final state = _ShellState();
      addTearDown(state.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = wide
          ? const Size(1180, 800)
          : const Size(360, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(MusicSyncApp(appState: state));
      await tester.pumpAndSettle();
      final shell = tester.state(find.byType(HomeShell));
      Future<void> tapLabel(String text) async {
        final item = find.text(text).last;
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      expect(
        find.byType(wide ? NavigationRail : NavigationBar),
        findsOneWidget,
      );
      await tapLabel('设置');
      expect(find.text('主题').hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('主题')).dy,
        lessThan(tester.getTopLeft(find.text('目录与存储')).dy),
      );
      await tapLabel('主题');
      expect(find.text('Material Design 3'), findsOneWidget);
      final route = ModalRoute.of(tester.element(find.byType(ThemeScreen)));
      await tapLabel('Miuix');
      expect(state.settings.uiStyle, UiStyle.miuix);
      expect(
        ModalRoute.of(tester.element(find.byType(ThemeScreen))),
        same(route),
      );
      expect(find.byType(mx.MiuixSmallTopAppBar), findsOneWidget);
      expect(find.byType(mx.MiuixSwitchPreference), findsOneWidget);
      expect(find.byType(mx.MiuixRadioButtonPreference), findsNWidgets(4));
      await tapLabel('深色');
      await tapLabel('AMOLED 暗夜模式');
      await tapLabel('自定义颜色');
      final mono = find.byTooltip('黑白灰');
      await tester.ensureVisible(mono);
      await tester.pumpAndSettle();
      await tester.tap(mono);
      await tester.pumpAndSettle();
      expect(find.byTooltip('#3F51B5'), findsOneWidget);
      expect(state.settings.customMonochrome, isTrue);
      final theme = mx.MiuixTheme.of(tester.element(find.byType(ThemeScreen)));
      expect(theme.brightness, Brightness.dark);
      expect(theme.colors.surface, Colors.black);
      expect(theme.colors.primary.r, theme.colors.primary.g);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(HomeShell)), same(shell));
      expect(
        find.byType(wide ? mx.MiuixNavigationRail : mx.MiuixNavigationBar),
        findsOneWidget,
      );
      expect(find.byType(mx.MiuixArrowPreference), findsWidgets);
      await tapLabel('主题');
      await tapLabel('Material Design 3');
      expect(state.settings.uiStyle, UiStyle.md3);
      expect(state.settings.customMonochrome, isTrue);
      expect(state.settings.amoledDark, isTrue);
      expect(find.byType(SwitchListTile), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.byType(wide ? NavigationRail : NavigationBar),
        findsOneWidget,
      );
      expect(tester.state(find.byType(HomeShell)), same(shell));
    });
  }
}
