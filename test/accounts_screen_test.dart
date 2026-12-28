import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/app/ui_style.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/models/platform_account.dart';
import 'package:music_sync/core/models/playlist.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/ui/screens/accounts_screen.dart';
import 'package:music_sync/ui/widgets/device_dialog.dart';
import 'package:music_sync/ui/widgets/ui_dialog.dart';

class _Platform extends MusicPlatformAdapter {
  _Platform(
    this.displayName,
    String? nickname, {
    this.icon = Icons.music_note,
    this.accentColor = Colors.blue,
    String? membership,
  }) {
    if (nickname != null) {
      currentAccount = PlatformAccount(
        platformId: id,
        userId: '12345',
        nickname: nickname,
        isVip: membership != null,
        vipLabel: membership,
      );
    }
  }

  @override
  String get id => displayName;
  @override
  final String displayName;
  @override
  final IconData icon;
  @override
  final Color accentColor;
  @override
  PlatformAccount? currentAccount;
  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities();
  @override
  Future<PlatformAccount?> refreshAccount() async => currentAccount;
  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async => [];
  @override
  Future<void> logout() async => currentAccount = null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Accounts extends AppState {
  _Accounts(List<MusicPlatformAdapter> platforms)
    : super(registry: PlatformRegistry(platforms));

  @override
  Future<void> persistSessions() async {}
}

Widget _app(UiStyle style, Widget home, {bool reduceMotion = false}) {
  final theme = AppTheme.build(
    Brightness.light,
    settings: AppSettings(uiStyle: style),
  );
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: AppUi(style: style, theme: theme, child: child!),
    ),
    home: home,
  );
}

void main() {
  for (final style in UiStyle.values) {
    testWidgets(
      'account overview and single expanded account in ${style.name}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 568);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final state = _Accounts([
          _Platform('网易云音乐', '很长的账号昵称会截断而不会挤掉会员状态', membership: '黑胶 VIP'),
          _Platform('酷狗音乐', '听众'),
          _Platform(
            'QQ 音乐',
            null,
            icon: Icons.queue_music_rounded,
            accentColor: Colors.green,
          ),
        ]);
        addTearDown(state.dispose);
        await tester.pumpWidget(_app(style, AccountsScreen(appState: state)));
        await tester.pumpAndSettle();
        expect(find.text('已登录 2 / 3'), findsOneWidget);
        expect(find.text('黑胶 VIP'), findsOneWidget);
        expect(find.text('登录'), findsOneWidget);
        if (style == UiStyle.miuix) {
          expect(find.widgetWithText(mx.MiuixTextButton, '登录'), findsOneWidget);
        } else {
          expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
        }
        expect(find.text('账号 ID'), findsNothing);
        expect(find.text('退出登录'), findsNothing);
        expect(find.text('导出登录身份'), findsNothing);
        Future<void> tap(String label) async {
          final target = find.text(label);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('网易云音乐');
        expect(find.text('最高 FLAC'), findsOneWidget);
        expect(find.text('0 个'), findsOneWidget);
        await tap('酷狗音乐');
        expect(find.text('最高 FLAC'), findsNothing);
        expect(find.text('账号 ID'), findsOneWidget);
        expect(find.text('导出登录身份'), findsOneWidget);
        await tap('退出登录');
        expect(find.text('退出 酷狗音乐？'), findsOneWidget);
        await tap('取消');
        expect(state.registry.all[1].isLoggedIn, isTrue);
        await tap('退出登录');
        await tap('确认退出');
        expect(find.text('已登录 1 / 3'), findsOneWidget);
        expect(find.text('退出登录'), findsNothing);
        expect(find.text('登录'), findsNWidgets(2));
        await tap('导入登录身份');
        await tap('取消');
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final size in [const Size(390, 780), const Size(980, 680)]) {
    testWidgets('Miuix dialog enters and exits on $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const panel = ValueKey('panel');
      Widget home() => Scaffold(
        body: Builder(
          builder: (context) {
            Widget dialog(BuildContext ctx) => UiDialog(
              title: const Text('标题'),
              content: const SizedBox(key: panel, height: 90),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('关闭'),
                ),
              ],
            );
            return Column(
              children: [
                TextButton(
                  onPressed: () =>
                      showUiDialog<void>(context: context, builder: dialog),
                  child: const Text('设置'),
                ),
                TextButton(
                  onPressed: () =>
                      showDeviceDialog<void>(context: context, builder: dialog),
                  child: const Text('设备'),
                ),
              ],
            );
          },
        ),
      );
      await tester.pumpWidget(_app(UiStyle.miuix, home()));
      Rect measure() => tester.getRect(find.byKey(panel));
      for (final label in ['设置', '设备']) {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        final entering = measure();
        await tester.pumpAndSettle();
        final resting = measure();
        await tester.tap(find.text('关闭'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 115));
        final exiting = measure();
        for (final rect in [entering, exiting]) {
          if (size.width < 600) {
            expect(rect.top, greaterThan(resting.top + 10));
          } else {
            expect(rect.width, lessThan(resting.width - 2));
          }
        }
        await tester.pumpAndSettle();
        expect(find.byKey(panel), findsNothing);
      }
      await tester.pumpWidget(_app(UiStyle.miuix, home(), reduceMotion: true));
      await tester.tap(find.text('设置'));
      await tester.pump();
      expect(
        ModalRoute.of(tester.element(find.byKey(panel)))!.transitionDuration,
        Duration.zero,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    });
  }
}
