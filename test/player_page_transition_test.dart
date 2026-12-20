import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/ui/screens/player_page.dart';
import 'package:music_sync/ui/widgets/md3_pill_switcher.dart';

Track _track() => const Track(
  platformId: 'test',
  songId: '1',
  title: '切换动画测试',
  artists: ['测试歌手'],
  durationMs: 180000,
);

Future<AppState> _createPlayerState(WidgetTester tester) async {
  final tempDir = Directory.systemTemp.createTempSync('player_transition_');
  addTearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
  final state = AppState(
    configStore: ConfigStore(baseDirectory: tempDir),
  );
  addTearDown(state.dispose);
  await tester.runAsync(() async {
    await state.init();
    state.playerService.restoreState({
      'queue': [_track().toJson()],
      'queueIndex': 0,
      'durationMs': 180000,
      'positionMs': 0,
    });
  });
  return state;
}

void main() {
  testWidgets(
    'compact player keeps destination tab selected while crossing middle page',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = await _createPlayerState(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: PlayerPage(appState: state),
        ),
      );
      await tester.pumpAndSettle();

      final switcher = find.byType(Md3PillSwitcher<int>);
      expect(switcher, findsOneWidget);
      expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);

      await tester.tap(
        find.descendant(
          of: switcher,
          matching: find.byIcon(Icons.queue_music_rounded),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 0);

      await tester.tap(
        find.descendant(
          of: switcher,
          matching: find.byIcon(Icons.lyrics_rounded),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 24));
        expect(
          tester.widget<Md3PillSwitcher<int>>(switcher).selected,
          2,
          reason: 'Programmatic page change must not bounce through page 1',
        );
      }

      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.controller!.page, closeTo(2, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('player swipe still updates the selected tab naturally', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _createPlayerState(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: PlayerPage(appState: state),
      ),
    );
    await tester.pumpAndSettle();

    final switcher = find.byType(Md3PillSwitcher<int>);
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);

    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 2);

    await tester.drag(find.byType(PageView), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
  });

  testWidgets('wide player right pane switches cleanly without layout errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _createPlayerState(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: PlayerPage(appState: state),
      ),
    );
    await tester.pumpAndSettle();

    final switcher = find.byType(Md3PillSwitcher<int>);
    expect(switcher, findsOneWidget);
    await tester.tap(
      find.descendant(
        of: switcher,
        matching: find.byIcon(Icons.queue_music_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('播放来源'), findsOneWidget);
  });
}
